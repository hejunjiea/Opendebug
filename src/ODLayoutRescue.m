#import "ODLayoutRescue.h"

#include <errno.h>
#include <sys/stat.h>

static BOOL ODLayoutPathExists(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0;
}

static NSString *ODLayoutCanonicalPath(NSString *path) {
    NSString *resolved = path.stringByResolvingSymlinksInPath;
    return resolved.length ? resolved : path;
}

static NSString *ODLayoutIdentity(NSString *path, NSDictionary *attrs) {
    NSNumber *fsNumber = attrs[NSFileSystemNumber];
    NSNumber *fileNumber = attrs[NSFileSystemFileNumber];
    if (fsNumber && fileNumber) {
        return [NSString stringWithFormat:@"%@:%@", fsNumber, fileNumber];
    }
    return ODLayoutCanonicalPath(path);
}

static NSString *ODLayoutBackupPath(NSString *source, NSString *timestamp) {
    NSString *candidate = [source stringByAppendingFormat:@".rescue-backup-%@", timestamp];
    NSUInteger suffix = 2;
    while (ODLayoutPathExists(candidate)) {
        candidate = [source stringByAppendingFormat:@".rescue-backup-%@-%lu", timestamp,
                     (unsigned long)suffix++];
    }
    return candidate;
}

static BOOL ODLayoutTimestampIsSafe(NSString *timestamp) {
    if (timestamp.length == 0) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_"];
    return [timestamp rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

NSArray<NSString *> *ODLayoutCacheFileNames(void) {
    return @[
        @"RecentAppLayouts.pb.lzfse",
        @"RecentAppLayouts.pb",
        @"SBRecentAppLayouts.plist",
    ];
}

NSArray<NSString *> *ODLayoutCacheDirectories(NSString *jbroot) {
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithObjects:
        @"/private/var/mobile/Library/SpringBoard",
        @"/var/mobile/Library/SpringBoard",
        @"/rootfs/private/var/mobile/Library/SpringBoard",
        @"/rootfs/var/mobile/Library/SpringBoard",
        nil];
    if (jbroot.length) {
        NSString *jb = [jbroot stringByAppendingString:@"/var/mobile/Library/SpringBoard"];
        if (![paths containsObject:jb]) [paths addObject:jb];
    }
    return paths;
}

static NSDictionary<NSString *, id> *ODLayoutDiscover(NSArray<NSString *> *directories,
                                                       NSArray<NSString *> *fileNames) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray array];
    NSMutableArray<NSString *> *errors = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    for (NSString *directory in directories) {
        for (NSString *name in fileNames) {
            NSString *source = [directory stringByAppendingPathComponent:name];
            NSError *attrsError = nil;
            NSDictionary *attrs = [fm attributesOfItemAtPath:source error:&attrsError];
            if (!attrs) {
                struct stat st;
                errno = 0;
                if (lstat(source.fileSystemRepresentation, &st) == 0) {
                    [errors addObject:[NSString stringWithFormat:@"无法读取 %@: %@", source,
                                      attrsError.localizedDescription ?: @"unknown error"]];
                }
                continue;
            }

            NSString *identity = ODLayoutIdentity(source, attrs);
            if ([seen containsObject:identity]) continue;
            [seen addObject:identity];

            NSString *type = attrs[NSFileType] ?: @"unknown";
            [entries addObject:@{
                @"source": source,
                @"path": ODLayoutCanonicalPath(source),
                @"type": type,
                @"size": attrs[NSFileSize] ?: @0,
                @"identity": identity,
            }];
        }
    }

    return @{ @"entries": entries, @"errors": errors };
}

NSDictionary<NSString *, id> *ODLayoutStatus(NSArray<NSString *> *directories,
                                              NSArray<NSString *> *fileNames) {
    return ODLayoutDiscover(directories, fileNames);
}

NSDictionary<NSString *, id> *ODLayoutClean(NSArray<NSString *> *directories,
                                             NSArray<NSString *> *fileNames,
                                             NSString *timestamp,
                                             ODLayoutRebootFunction reboot) {
    NSMutableDictionary<NSString *, id> *result = [@{
        @"moves": [NSMutableArray array],
        @"errors": [NSMutableArray array],
        @"rollbackErrors": [NSMutableArray array],
        @"rebootAttempted": @NO,
        @"rolledBack": @NO,
    } mutableCopy];

    if (!ODLayoutTimestampIsSafe(timestamp)) {
        [result[@"errors"] addObject:@"备份时间戳为空或包含不安全字符"];
        return result;
    }

    NSDictionary *discovery = ODLayoutDiscover(directories, fileNames);
    NSArray<NSDictionary<NSString *, id> *> *entries = discovery[@"entries"];
    NSMutableArray<NSString *> *errors = result[@"errors"];
    [errors addObjectsFromArray:discovery[@"errors"]];
    if (errors.count) return result;
    if (entries.count == 0) {
        result[@"noFiles"] = @YES;
        return result;
    }

    for (NSDictionary<NSString *, id> *entry in entries) {
        NSString *source = entry[@"source"];
        NSString *type = entry[@"type"];
        if (![type isEqualToString:NSFileTypeRegular] &&
            ![type isEqualToString:NSFileTypeSymbolicLink]) {
            [errors addObject:[NSString stringWithFormat:@"%@ 不是普通文件或符号链接（%@）",
                              source, type]];
        }
    }
    if (errors.count) return result;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *moves = result[@"moves"];
    for (NSDictionary<NSString *, id> *entry in entries) {
        NSString *source = entry[@"source"];
        NSString *backup = ODLayoutBackupPath(source, timestamp);
        NSError *moveError = nil;
        if (![fm moveItemAtPath:source toPath:backup error:&moveError]) {
            [errors addObject:[NSString stringWithFormat:@"%@ → %@: %@", source, backup,
                              moveError.localizedDescription ?: @"unknown error"]];
            break;
        }

        BOOL sourceGone = !ODLayoutPathExists(source);
        BOOL backupExists = ODLayoutPathExists(backup);
        if (!sourceGone || !backupExists) {
            NSError *verifyError = nil;
            if (backupExists) {
                [fm moveItemAtPath:backup toPath:source error:&verifyError];
            }
            [errors addObject:[NSString stringWithFormat:
                @"%@ 移动后校验失败（sourceGone=%d backupExists=%d）",
                source, sourceGone, backupExists]];
            break;
        }
        [moves addObject:@{ @"source": source, @"backup": backup }];
    }

    if (errors.count) {
        NSMutableArray<NSString *> *rollbackErrors = result[@"rollbackErrors"];
        for (NSDictionary<NSString *, NSString *> *move in [moves reverseObjectEnumerator]) {
            NSString *source = move[@"source"];
            NSString *backup = move[@"backup"];
            if (ODLayoutPathExists(source)) {
                [rollbackErrors addObject:[NSString stringWithFormat:
                    @"回滚失败：源路径已存在 %@", source]];
                continue;
            }
            NSError *rollbackError = nil;
            if (![fm moveItemAtPath:backup toPath:source error:&rollbackError] ||
                ODLayoutPathExists(backup) || !ODLayoutPathExists(source)) {
                [rollbackErrors addObject:[NSString stringWithFormat:
                    @"回滚失败：%@ → %@: %@", backup, source,
                    rollbackError.localizedDescription ?: @"post-move verification failed"]];
            }
        }
        if (rollbackErrors.count == 0) {
            result[@"rolledBack"] = @YES;
            [moves removeAllObjects];
        }
        return result;
    }

    if (!reboot) {
        [errors addObject:@"重启回调不可用；备份已保留，未重启用户空间"];
        return result;
    }

    NSString *rebootDetail = nil;
    result[@"rebootAttempted"] = @YES;
    int rc = reboot(&rebootDetail);
    result[@"rebootRC"] = @(rc);
    result[@"rebootDetail"] = rebootDetail ?: @"launchctl reboot userspace";
    return result;
}
