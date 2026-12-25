#import "ODDaemonFileService.h"
#import "ODDaemonProcessRunner.h"
#include <sys/stat.h>

static const NSUInteger kODFileDefaultMaxReadBytes = 512u * 1024u;
static const NSUInteger kODFileHardMaxReadBytes = 4u * 1024u * 1024u;

static NSString *ODFileTypeString(mode_t mode) {
    if (S_ISDIR(mode)) return @"directory";
    if (S_ISLNK(mode)) return @"symlink";
    if (S_ISREG(mode)) return @"file";
    if (S_ISFIFO(mode)) return @"fifo";
    if (S_ISSOCK(mode)) return @"socket";
    if (S_ISCHR(mode)) return @"char_device";
    if (S_ISBLK(mode)) return @"block_device";
    return @"unknown";
}

static NSString *ODFileModeOctal(mode_t mode) {
    return [NSString stringWithFormat:@"%03o", (unsigned)(mode & 07777)];
}

@implementation ODDaemonFileService

+ (instancetype)sharedService {
    static ODDaemonFileService *service = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        service = [[ODDaemonFileService alloc] init];
    });
    return service;
}

- (nullable NSDictionary<NSString *, id> *)listDirectoryAtPath:(NSString *)path
                                                          error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        if (error) *error = @"path is required";
        return nil;
    }
    NSString *resolved = ODResolvedJailbreakPath(path);
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:resolved isDirectory:&isDir]) {
        if (error) *error = [NSString stringWithFormat:@"No such file or directory: %@", path];
        return nil;
    }
    if (!isDir) {
        if (error) *error = @"path is not a directory; use read_file";
        return nil;
    }
    NSError *listError = nil;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:resolved error:&listError];
    if (!names) {
        if (error) *error = [NSString stringWithFormat:@"Cannot list directory: %@",
                             listError.localizedDescription ?: @"permission denied"];
        return nil;
    }
    NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray array];
    for (NSString *name in [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        NSString *child = [resolved stringByAppendingPathComponent:name];
        struct stat st;
        NSMutableDictionary<NSString *, id> *entry = [@{@"name": name} mutableCopy];
        if (lstat(child.fileSystemRepresentation, &st) == 0) {
            entry[@"type"] = ODFileTypeString(st.st_mode);
            entry[@"size"] = @((long long)st.st_size);
            entry[@"mode"] = ODFileModeOctal(st.st_mode);
            entry[@"mtime"] = @((long long)st.st_mtimespec.tv_sec);
            if (S_ISLNK(st.st_mode)) {
                char buffer[1024];
                ssize_t n = readlink(child.fileSystemRepresentation, buffer, sizeof(buffer) - 1);
                if (n > 0) {
                    buffer[n] = '\0';
                    entry[@"symlink_target"] = [NSString stringWithUTF8String:buffer] ?: @"";
                }
            }
        } else {
            entry[@"type"] = @"unknown";
        }
        [entries addObject:entry];
    }
    return @{@"path": path, @"resolved_path": resolved, @"entries": entries};
}

- (nullable NSDictionary<NSString *, id> *)readFileAtPath:(NSString *)path
                                                 maxBytes:(NSUInteger)maxBytes
                                                   binary:(BOOL)binary
                                                    error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        if (error) *error = @"path is required";
        return nil;
    }
    if (maxBytes == 0) maxBytes = kODFileDefaultMaxReadBytes;
    if (maxBytes > kODFileHardMaxReadBytes) maxBytes = kODFileHardMaxReadBytes;

    NSString *resolved = ODResolvedJailbreakPath(path);
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:resolved isDirectory:&isDir]) {
        if (error) *error = [NSString stringWithFormat:@"No such file or directory: %@", path];
        return nil;
    }
    if (isDir) {
        if (error) *error = @"path is a directory; use list_dir";
        return nil;
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:resolved];
    if (!handle) {
        if (error) *error = [NSString stringWithFormat:@"Cannot open file: %@ (permission denied or unreadable)", path];
        return nil;
    }
    NSData *data = nil;
    @try {
        data = [handle readDataOfLength:maxBytes + 1];
    } @catch (NSException *exception) {
        (void)exception;
        data = nil;
    }
    @try {
        [handle closeFile];
    } @catch (NSException *exception) {
        (void)exception;
    }
    if (!data) {
        if (error) *error = [NSString stringWithFormat:@"Cannot read file: %@", path];
        return nil;
    }
    BOOL truncated = NO;
    if (data.length > maxBytes) {
        truncated = YES;
        data = [data subdataWithRange:NSMakeRange(0, maxBytes)];
    }
    NSString *encoding = @"utf8";
    NSString *content = nil;
    if (!binary) {
        content = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    }
    if (!content) {
        encoding = @"base64";
        content = [data base64EncodedStringWithOptions:0];
    }
    return @{
        @"path": path,
        @"resolved_path": resolved,
        @"size": @(data.length),
        @"encoding": encoding,
        @"content": content ?: @"",
        @"truncated": @(truncated),
        @"hint": truncated ? @"输出已截断；可增大 max_bytes（上限 4 MiB）分块读取" : @"",
    };
}

- (nullable NSDictionary<NSString *, id> *)writeFileAtPath:(NSString *)path
                                                   content:(NSString *)content
                                                  encoding:(nullable NSString *)encoding
                                                     error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        if (error) *error = @"path is required";
        return nil;
    }
    if (![content isKindOfClass:[NSString class]]) content = @"";
    NSData *data = nil;
    if ([encoding isEqualToString:@"base64"]) {
        NSArray<NSString *> *parts = [content componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        data = [[NSData alloc] initWithBase64EncodedString:[parts componentsJoinedByString:@""] options:0];
        if (!data) {
            if (error) *error = @"content is not valid base64";
            return nil;
        }
    } else if (encoding.length == 0 || [encoding isEqualToString:@"utf8"]) {
        data = [content dataUsingEncoding:NSUTF8StringEncoding];
        if (!data) {
            if (error) *error = @"content is not valid UTF-8";
            return nil;
        }
    } else {
        if (error) *error = @"encoding must be utf8 or base64";
        return nil;
    }
    NSString *resolved = ODResolvedJailbreakPath(path);
    NSError *writeError = nil;
    if (![data writeToFile:resolved options:NSDataWritingAtomic error:&writeError]) {
        if (error) *error = [NSString stringWithFormat:@"Cannot write file: %@",
                             writeError.localizedDescription ?: @"permission denied"];
        return nil;
    }
    return @{@"path": path, @"resolved_path": resolved, @"bytes_written": @(data.length)};
}

@end
