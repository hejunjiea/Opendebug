#import "ODDaemonLogService.h"
#import "ODDaemonProcessRunner.h"
#include <string.h>

static const NSInteger kODLogDefaultMaxLines = 500;
static const NSInteger kODLogHardMaxLines = 5000;
static const NSInteger kODLogDefaultSeconds = 5;
static const NSInteger kODLogMaxSeconds = 60;
static const NSInteger kODCrashDefaultLimit = 30;

static NSArray<NSString *> *ODLogDefaultCrashDirectories(void) {
    return @[
        @"/var/mobile/Library/Logs/CrashReporter",
        @"/var/mobile/Library/Logs/CrashReporter/Retired",
        @"/Library/Logs/CrashReporter",
    ];
}

@implementation ODDaemonLogService

+ (instancetype)sharedService {
    static ODDaemonLogService *service = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        service = [[ODDaemonLogService alloc] init];
        service.crashDirectories = ODLogDefaultCrashDirectories();
    });
    return service;
}

- (nullable NSDictionary<NSString *, id> *)syslogWithProcess:(nullable NSString *)process
                                                       level:(nullable NSString *)level
                                                 lastSeconds:(NSInteger)lastSeconds
                                                    maxLines:(NSInteger)maxLines
                                                       error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (maxLines <= 0) maxLines = kODLogDefaultMaxLines;
    if (maxLines > kODLogHardMaxLines) maxLines = kODLogHardMaxLines;
    if (lastSeconds <= 0) lastSeconds = kODLogDefaultSeconds;
    if (lastSeconds > kODLogMaxSeconds) lastSeconds = kODLogMaxSeconds;

    NSString *helper = self.logReaderPath.length ? self.logReaderPath : ODResolvedJailbreakPath(@"/usr/bin/odebug-logreader");
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:helper]) {
        if (error) *error = @"odebug-logreader helper not installed";
        return nil;
    }

    NSMutableArray<NSString *> *args = [NSMutableArray array];
    [args addObject:@"--seconds"];
    [args addObject:[NSString stringWithFormat:@"%ld", (long)lastSeconds]];
    [args addObject:@"--max-lines"];
    [args addObject:[NSString stringWithFormat:@"%ld", (long)maxLines]];
    if (process.length) {
        [args addObject:@"--process"];
        [args addObject:process];
    }
    if (level.length && ![level isEqualToString:@"all"]) {
        [args addObject:@"--level"];
        [args addObject:level];
    }

    // 采集窗口之外再留 10 秒余量给启动、刷新与退出。
    NSTimeInterval timeout = (NSTimeInterval)lastSeconds + 10.0;
    const NSUInteger maxBytes = 4u * 1024u * 1024u;
    NSString *launchError = nil;
    NSDictionary<NSString *, id> *run = nil;
    if (self.processRunner) {
        run = self.processRunner(helper, args, timeout, maxBytes, &launchError);
    } else {
        run = ODRunProcess(helper, args, ODJailbreakEnvironment(), YES, timeout, maxBytes, nil, &launchError);
    }
    if (!run) {
        if (error) *error = launchError.length ? launchError : @"odebug-logreader failed to start";
        return nil;
    }
    if ([run[@"timed_out"] boolValue]) {
        if (error) *error = [NSString stringWithFormat:@"odebug-logreader timed out after %.0f seconds", timeout];
        return nil;
    }

    id outputObject = run[@"output"];
    NSData *output = nil;
    if ([outputObject isKindOfClass:[NSData class]]) {
        output = outputObject;
    } else if ([outputObject isKindOfClass:[NSString class]]) {
        output = [(NSString *)outputObject dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    } else {
        output = [NSData data];
    }
    BOOL captureTruncated = [run[@"truncated"] boolValue];
    int exitCode = [run[@"exit_code"] isKindOfClass:[NSNumber class]] ? [run[@"exit_code"] intValue] : -1;

    // 逐行独立解码：字节上限即使切在 UTF-8 字符中间，也不影响前面的完整条目。
    NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray array];
    NSDictionary<NSString *, id> *summary = nil;
    NSString *helperError = nil;
    const uint8_t *bytes = output.bytes;
    for (NSUInteger offset = 0; offset < output.length;) {
        const uint8_t *line = bytes + offset;
        const uint8_t *newline = memchr(line, '\n', output.length - offset);
        NSUInteger length = newline ? (NSUInteger)(newline - line) : output.length - offset;
        offset += length + (newline != NULL);
        if (length == 0 || (!newline && captureTruncated)) continue;

        NSData *lineData = [NSData dataWithBytes:line length:length];
        id object = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:NULL];
        if (![object isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary<NSString *, id> *record = object;
        if ([record[@"_summary"] isEqual:@YES]) {
            summary = record;
        } else if ([record[@"_error"] isKindOfClass:[NSString class]]) {
            helperError = record[@"_error"];
        } else {
            [entries addObject:record];
        }
    }

    if (entries.count == 0 && (helperError.length || exitCode != 0 || (!summary && !captureTruncated))) {
        if (error) {
            if (helperError.length) *error = helperError;
            else if (exitCode != 0) *error = [NSString stringWithFormat:@"odebug-logreader exited with status %d", exitCode];
            else *error = @"odebug-logreader returned no capture summary";
        }
        return nil;
    }

    NSNumber *reportedCount = [summary[@"count"] isKindOfClass:[NSNumber class]] ? summary[@"count"] : nil;
    BOOL truncated = captureTruncated || exitCode != 0 || helperError.length || !summary ||
                     [summary[@"truncated"] isEqual:@YES] ||
                     (reportedCount && reportedCount.unsignedIntegerValue != entries.count);
    return @{
        @"entries": entries,
        @"count": @(entries.count),
        @"capture_seconds": @(lastSeconds),
        @"process": process ?: @"",
        @"mode": @"live_stream",
        @"truncated": @(truncated),
    };
}

- (nullable NSDictionary<NSString *, id> *)crashLogsForBundleId:(nullable NSString *)bundleId
                                                           limit:(NSInteger)limit
                                                           error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (limit <= 0) limit = kODCrashDefaultLimit;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *directories = self.crashDirectories.count ? self.crashDirectories : ODLogDefaultCrashDirectories();
    NSMutableArray<NSMutableDictionary<NSString *, id> *> *reports = [NSMutableArray array];
    NSMutableArray<NSString *> *scanned = [NSMutableArray array];
    NSMutableArray<NSDictionary<NSString *, id> *> *directoryStatus = [NSMutableArray array];
    NSMutableArray<NSDictionary<NSString *, id> *> *fileErrors = [NSMutableArray array];
    BOOL partial = NO;
    NSMutableSet<id> *seen = [NSMutableSet set];

    for (NSString *dir in directories) {
        NSString *resolved = ODResolvedJailbreakPath(dir);
        NSArray<NSString *> *candidates = [resolved isEqualToString:dir] ? @[dir] : @[resolved, dir];
        for (NSString *candidate in candidates) {
            NSMutableDictionary<NSString *, id> *status = [@{@"requested_path": dir, @"path": candidate} mutableCopy];
            [directoryStatus addObject:status];

            NSError *directoryError = nil;
            NSDictionary<NSFileAttributeKey, id> *attributes = [fm attributesOfItemAtPath:candidate error:&directoryError];
            NSArray<NSString *> *names = nil;
            if (!attributes) {
                BOOL missing = [directoryError.domain isEqualToString:NSCocoaErrorDomain] &&
                    (directoryError.code == NSFileNoSuchFileError || directoryError.code == NSFileReadNoSuchFileError);
                status[@"exists"] = missing ? @NO : NSNull.null;
                status[@"status"] = missing ? @"missing" : @"unreadable";
            } else {
                status[@"exists"] = @YES;
                NSString *type = attributes[NSFileType];
                if ([type isEqualToString:NSFileTypeDirectory] || [type isEqualToString:NSFileTypeSymbolicLink]) {
                    BOOL isDirectory = [type isEqualToString:NSFileTypeDirectory];
                    if (!isDirectory && [fm fileExistsAtPath:candidate isDirectory:&isDirectory] && !isDirectory) {
                        status[@"status"] = @"not_dir";
                        continue;
                    }
                    if (isDirectory && ![scanned containsObject:dir]) [scanned addObject:dir];
                    directoryError = nil;
                    names = [fm contentsOfDirectoryAtPath:candidate error:&directoryError];
                    status[@"status"] = names ? @"listed" : @"unreadable";
                } else {
                    status[@"status"] = @"not_dir";
                }
            }
            if (directoryError) {
                status[@"error"] = @{@"domain": directoryError.domain ?: NSCocoaErrorDomain,
                                     @"code": @(directoryError.code),
                                     @"message": directoryError.localizedDescription ?: @"Cannot read directory"};
            }
            if ([status[@"status"] isEqual:@"unreadable"]) partial = YES;
            if (!names) continue;

            for (NSString *name in names) {
                NSString *lower = name.lowercaseString;
                if (![lower hasSuffix:@".ips"] && ![lower hasSuffix:@".crash"]) continue;
                if (bundleId.length && ![name hasPrefix:bundleId]) continue;

                NSString *full = [candidate stringByAppendingPathComponent:name];
                NSError *attributeError = nil;
                NSDictionary<NSFileAttributeKey, id> *attrs = [fm attributesOfItemAtPath:full error:&attributeError];
                if (!attrs) {
                    partial = YES;
                    [fileErrors addObject:@{@"path": full,
                        @"error": @{@"domain": attributeError.domain ?: NSCocoaErrorDomain,
                                    @"code": @(attributeError ? attributeError.code : NSFileReadUnknownError),
                                    @"message": attributeError.localizedDescription ?: @"Cannot read file attributes"}}];
                    continue;
                }
                if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
                NSNumber *filesystem = attrs[NSFileSystemNumber];
                NSNumber *inode = attrs[NSFileSystemFileNumber];
                id key = (filesystem && inode.unsignedLongLongValue)
                    ? (id)@[filesystem, inode] : full.stringByStandardizingPath;
                if ([seen containsObject:key]) continue;
                [seen addObject:key];
                long long size = [attrs[NSFileSize] longLongValue];
                NSDate *mtime = attrs[NSFileModificationDate];
                [reports addObject:[@{
                    @"name": name,
                    @"path": full,
                    @"date": @(mtime ? mtime.timeIntervalSince1970 : 0),
                    @"size": @(size),
                } mutableCopy]];
            }
        }
    }

    [reports sortUsingComparator:^NSComparisonResult(NSDictionary<NSString *, id> *a, NSDictionary<NSString *, id> *b) {
        return [b[@"date"] compare:a[@"date"]];
    }];
    NSUInteger totalMatched = reports.count;
    BOOL truncated = totalMatched > (NSUInteger)limit;
    if (truncated) [reports removeObjectsInRange:NSMakeRange((NSUInteger)limit, reports.count - (NSUInteger)limit)];
    for (NSMutableDictionary<NSString *, id> *report in reports) {
        report[@"date"] = @([report[@"date"] longLongValue]);
    }

    return @{
        @"reports": reports,
        @"count": @(reports.count),
        @"scanned_dirs": scanned,
        @"directory_status": directoryStatus,
        @"total_matched": @(totalMatched),
        @"truncated": @(truncated),
        @"partial": @(partial),
        @"file_errors": fileErrors,
    };
}

- (nullable NSDictionary<NSString *, id> *)crashLogContentAtPath:(NSString *)path
                                                            error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        if (error) *error = @"path is required";
        return nil;
    }
    // 列表已返回实际路径；这里不再做越狱前缀重映射，避免读到另一份报告。
    NSError *readError = nil;
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&readError];
    if (!content) {
        if (error) *error = [NSString stringWithFormat:@"Cannot read crash log: %@",
                             readError.localizedDescription ?: @"unreadable"];
        return nil;
    }
    return @{@"path": path, @"content": content};
}

@end
