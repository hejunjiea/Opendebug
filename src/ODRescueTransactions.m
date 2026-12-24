#import "ODRescueTransactions.h"
#import "ODLayoutRescue.h"

#include <CommonCrypto/CommonDigest.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

static NSString *ODStateDirectory(void) {
    const char *override = getenv("ODEBUG_STATE_DIR");
    return override && override[0]
        ? @(override)
        : @"/var/mobile/Library/Preferences/ODebugRE";
}

static NSString *ODManifestPath(void) {
    return [ODStateDirectory() stringByAppendingPathComponent:@"replica-manifest.json"];
}

static NSString *ODPlanPath(void) {
    return [ODStateDirectory() stringByAppendingPathComponent:@"rescue-plan.json"];
}

static NSString *ODJournalPath(void) {
    return [ODStateDirectory() stringByAppendingPathComponent:@"rescue-journal.jsonl"];
}

static NSString *ODTimestamp(void) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [formatter stringFromDate:[NSDate date]];
}

static NSString *ODISODate(NSDate *date) {
    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    return [formatter stringFromDate:date ?: [NSDate date]];
}

static BOOL ODEnsureStateDirectory(NSString **error) {
    NSError *createError = nil;
    if ([[NSFileManager defaultManager] createDirectoryAtPath:ODStateDirectory()
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&createError]) {
        return YES;
    }
    if (error) *error = createError.localizedDescription ?: @"cannot create state directory";
    return NO;
}

static NSDictionary *ODReadJSON(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

static BOOL ODWriteJSON(NSString *path, NSDictionary *value, NSString **error) {
    NSError *jsonError = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value
        options:(NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys) error:&jsonError];
    if (!data) {
        if (error) *error = jsonError.localizedDescription ?: @"JSON encoding failed";
        return NO;
    }
    NSError *writeError = nil;
    if (![data writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
        if (error) *error = writeError.localizedDescription ?: @"JSON write failed";
        return NO;
    }
    chmod(path.fileSystemRepresentation, 0644);
    return YES;
}

static NSString *ODSHA256(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    if (!data) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH] = {0};
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *result = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [result appendFormat:@"%02x", digest[i]];
    return result;
}

static NSString *ODUniqueSuffixPath(NSString *path, NSString *suffix) {
    NSString *candidate = [path stringByAppendingFormat:@".%@", suffix];
    NSUInteger index = 2;
    while ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
        candidate = [path stringByAppendingFormat:@".%@-%lu", suffix, (unsigned long)index++];
    }
    return candidate;
}

static BOOL ODAppendJournal(NSDictionary *entry) {
    if (!ODEnsureStateDirectory(NULL)) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:entry
        options:NSJSONWritingSortedKeys error:NULL];
    if (!data) return NO;
    NSMutableData *line = [data mutableCopy];
    [line appendBytes:"\n" length:1];
    FILE *file = fopen(ODJournalPath().fileSystemRepresentation, "a");
    if (!file) return NO;
    fwrite(line.bytes, 1, line.length, file);
    fclose(file);
    chmod(ODJournalPath().fileSystemRepresentation, 0644);
    return YES;
}

static BOOL ODPortOpen(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_port = htons((uint16_t)port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    BOOL open = connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0;
    close(fd);
    return open;
}

static pid_t ODPIDOfName(const char *name) {
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t length = 0;
    if (sysctl(mib, 4, NULL, &length, NULL, 0) != 0) return 0;
    struct kinfo_proc *processes = malloc(length);
    if (!processes) return 0;
    if (sysctl(mib, 4, processes, &length, NULL, 0) != 0) {
        free(processes);
        return 0;
    }
    pid_t result = 0;
    size_t count = length / sizeof(struct kinfo_proc);
    for (size_t i = 0; i < count; i++) {
        if (strcmp(processes[i].kp_proc.p_comm, name) == 0) {
            result = processes[i].kp_proc.p_pid;
            break;
        }
    }
    free(processes);
    return result;
}

static NSString *ODBootSessionID(void) {
    size_t size = 0;
    if (sysctlbyname("kern.bootsessionuuid", NULL, &size, NULL, 0) != 0 ||
        size < 2 || size > 256) return @"unavailable";
    char value[257] = {0};
    if (sysctlbyname("kern.bootsessionuuid", value, &size, NULL, 0) != 0)
        return @"unavailable";
    value[MIN(size, sizeof(value) - 1)] = '\0';
    return @(value);
}

NSDictionary *ODReplicaSnapshotPaths(NSString *name,
                                     NSArray<NSString *> *paths,
                                     NSString *jbroot,
                                     NSString **error) {
    if (!name.length || paths.count == 0) {
        if (error) *error = @"replica name and at least one path are required";
        return nil;
    }
    if (!ODEnsureStateDirectory(error)) return nil;
    NSString *identifier = [NSString stringWithFormat:@"%@-%@", ODTimestamp(), [NSUUID UUID].UUIDString];
    NSString *backupDirectory = [ODStateDirectory() stringByAppendingPathComponent:
        [@"ReplicaBackups" stringByAppendingPathComponent:identifier]];
    NSError *directoryError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:backupDirectory
                                  withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
        if (error) *error = directoryError.localizedDescription ?: @"cannot create backup directory";
        return nil;
    }

    NSMutableArray *entries = [NSMutableArray array];
    NSFileManager *manager = [NSFileManager defaultManager];
    for (NSUInteger index = 0; index < paths.count; index++) {
        NSString *path = [paths[index] stringByStandardizingPath];
        BOOL exists = [manager fileExistsAtPath:path];
        NSString *backup = nil;
        if (exists) {
            backup = [backupDirectory stringByAppendingPathComponent:
                [NSString stringWithFormat:@"file-%lu", (unsigned long)index]];
            NSError *copyError = nil;
            if (![manager copyItemAtPath:path toPath:backup error:&copyError]) {
                if (error) *error = copyError.localizedDescription ?: @"backup copy failed";
                return nil;
            }
        }
        [entries addObject:@{
            @"path": path,
            @"existedAtStart": @(exists),
            @"originalSha256": exists && ODSHA256(path) ? ODSHA256(path) : [NSNull null],
            @"backup": backup ?: [NSNull null],
            @"quarantinedPath": [NSNull null],
        }];
    }
    NSDictionary *manifest = @{
        @"format": @"odebug-replica-manifest-v1",
        @"id": identifier,
        @"name": name,
        @"jbroot": jbroot ?: @"unknown",
        @"createdAt": ODTimestamp(),
        @"bootSessionID": ODBootSessionID(),
        @"status": @"snapshotted",
        @"entries": entries,
    };
    if (!ODWriteJSON(ODManifestPath(), manifest, error)) return nil;
    ODAppendJournal(@{@"event": @"snapshot", @"manifest": manifest});
    return manifest;
}

NSDictionary *ODReplicaStatus(NSString *jbroot) {
    NSDictionary *manifest = ODReadJSON(ODManifestPath());
    return manifest ?: @{ @"status": @"none", @"jbroot": jbroot ?: @"unknown" };
}

NSDictionary *ODReplicaMarkActive(NSString *jbroot, NSString **error) {
    NSMutableDictionary *manifest = [ODReadJSON(ODManifestPath()) mutableCopy];
    if (!manifest) {
        if (error) *error = @"no replica manifest";
        return nil;
    }
    NSString *status = manifest[@"status"];
    if (![status isEqualToString:@"snapshotted"] &&
        ![status isEqualToString:@"installed"]) {
        if (error) *error = [NSString stringWithFormat:
            @"finish requires snapshotted/installed manifest, current=%@", status];
        return nil;
    }
    NSMutableArray *entries = [manifest[@"entries"] mutableCopy];
    for (NSUInteger index = 0; index < entries.count; index++) {
        NSMutableDictionary *entry = [entries[index] mutableCopy];
        NSString *path = entry[@"path"];
        entry[@"currentSha256"] = ODSHA256(path) ?: [NSNull null];
        entries[index] = entry;
    }
    manifest[@"entries"] = entries;
    manifest[@"activatedAt"] = ODTimestamp();
    manifest[@"status"] = @"active";
    manifest[@"updatedAt"] = ODTimestamp();
    if (!ODWriteJSON(ODManifestPath(), manifest, error)) return nil;
    ODAppendJournal(@{@"event": @"activate", @"id": manifest[@"id"]});
    return manifest;
}

static BOOL ODUpdateManifest(NSMutableDictionary *manifest, NSString *status, NSString **error) {
    manifest[@"status"] = status;
    manifest[@"updatedAt"] = ODTimestamp();
    return ODWriteJSON(ODManifestPath(), manifest, error);
}

NSDictionary *ODReplicaQuarantine(NSString *jbroot,
                                  NSString **detail,
                                  NSString **error) {
    NSMutableDictionary *manifest = [ODReadJSON(ODManifestPath()) mutableCopy];
    if (!manifest) {
        if (error) *error = @"no replica manifest";
        return nil;
    }
    NSString *status = manifest[@"status"];
    if (![status isEqualToString:@"snapshotted"] &&
        ![status isEqualToString:@"active"] &&
        ![status isEqualToString:@"installed"]) {
        if (error) *error = [NSString stringWithFormat:
            @"quarantine requires active/snapshotted manifest, current=%@", status];
        return nil;
    }
    NSMutableArray *entries = [manifest[@"entries"] mutableCopy];
    if (!entries) {
        if (error) *error = @"manifest entries missing";
        return nil;
    }
    NSFileManager *manager = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *moved = [NSMutableArray array];
    for (NSUInteger index = 0; index < entries.count; index++) {
        NSMutableDictionary *entry = [entries[index] mutableCopy];
        NSString *path = entry[@"path"];
        if ([manager fileExistsAtPath:path]) {
            NSString *destination = ODUniqueSuffixPath(path,
                [@"rescue-disabled-" stringByAppendingString:ODTimestamp()]);
            NSError *moveError = nil;
            if (![manager moveItemAtPath:path toPath:destination error:&moveError]) {
                if (error) *error = moveError.localizedDescription ?: @"quarantine move failed";
                return nil;
            }
            entry[@"quarantinedPath"] = destination;
            [moved addObject:destination];
        }
        entries[index] = entry;
    }
    manifest[@"entries"] = entries;
    if (!ODUpdateManifest(manifest, @"quarantined", error)) return nil;
    if (detail) *detail = [NSString stringWithFormat:@"quarantined=%lu", (unsigned long)moved.count];
    ODAppendJournal(@{@"event": @"quarantine", @"paths": moved, @"id": manifest[@"id"]});
    return manifest;
}

NSDictionary *ODReplicaRollback(NSString *jbroot,
                                NSString **detail,
                                NSString **error) {
    NSMutableDictionary *manifest = [ODReadJSON(ODManifestPath()) mutableCopy];
    if (!manifest) {
        if (error) *error = @"no replica manifest";
        return nil;
    }
    if ([manifest[@"status"] isEqualToString:@"rolled-back"]) {
        if (error) *error = @"replica is already rolled back";
        return nil;
    }
    NSMutableArray *entries = [manifest[@"entries"] mutableCopy];
    NSFileManager *manager = [NSFileManager defaultManager];
    NSUInteger restored = 0;
    for (NSUInteger index = 0; index < entries.count; index++) {
        NSMutableDictionary *entry = [entries[index] mutableCopy];
        NSString *path = entry[@"path"];
        if ([manager fileExistsAtPath:path]) {
            NSString *preRollback = ODUniqueSuffixPath(path,
                [@"rescue-rollback-pre-" stringByAppendingString:ODTimestamp()]);
            NSError *moveError = nil;
            if (![manager moveItemAtPath:path toPath:preRollback error:&moveError]) {
                if (error) *error = moveError.localizedDescription ?: @"rollback move failed";
                return nil;
            }
            entry[@"rollbackPreimage"] = preRollback;
        }
        id backupValue = entry[@"backup"];
        NSString *backup = [backupValue isKindOfClass:[NSString class]] ? backupValue : nil;
        if (backup && [manager fileExistsAtPath:backup]) {
            NSError *copyError = nil;
            if (![manager copyItemAtPath:backup toPath:path error:&copyError]) {
                if (error) *error = copyError.localizedDescription ?: @"rollback restore failed";
                return nil;
            }
            restored++;
        }
        entries[index] = entry;
    }
    manifest[@"entries"] = entries;
    if (!ODUpdateManifest(manifest, @"rolled-back", error)) return nil;
    if (detail) *detail = [NSString stringWithFormat:@"restored=%lu", (unsigned long)restored];
    ODAppendJournal(@{@"event": @"rollback", @"restored": @(restored), @"id": manifest[@"id"]});
    return manifest;
}

static NSArray<NSDictionary *> *ODRecentCrashReports(NSUInteger limit) {
    NSArray<NSString *> *directories = @[
        @"/var/mobile/Library/Logs/CrashReporter",
        @"/var/mobile/Library/Logs/CrashReporter/Retired",
        @"/Library/Logs/CrashReporter",
    ];
    NSMutableArray<NSDictionary *> *reports = [NSMutableArray array];
    NSFileManager *manager = [NSFileManager defaultManager];
    for (NSString *directory in directories) {
        NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:directory error:NULL];
        for (NSString *name in names) {
            if (![name containsString:@"SpringBoard"] && ![name containsString:@"Jetsam"]) continue;
            NSString *path = [directory stringByAppendingPathComponent:name];
            NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
            if (!attributes) continue;
            NSData *data = [NSData dataWithContentsOfFile:path
                options:NSDataReadingMappedIfSafe error:NULL];
            NSString *body = data ? [[NSString alloc] initWithData:
                [data subdataWithRange:NSMakeRange(0, MIN(data.length, (NSUInteger)256 * 1024))]
                encoding:NSUTF8StringEncoding] : nil;
            BOOL layout = [body containsString:@"SBRecentAppLayouts"] ||
                          [body containsString:@"RecentAppLayouts"];
            BOOL tweakInject = [body containsString:@"TweakInject"];
            [reports addObject:@{
                @"path": path,
                @"name": name,
                @"size": @([attributes fileSize]),
                @"modifiedAt": ODISODate(attributes.fileModificationDate),
                @"layoutSignature": @(layout),
                @"tweakInjectSignature": @(tweakInject),
            }];
        }
    }
    [reports sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        return [right[@"modifiedAt"] compare:left[@"modifiedAt"]];
    }];
    return reports.count > limit ? [reports subarrayWithRange:NSMakeRange(0, limit)] : reports;
}

NSDictionary *ODRescueDiagnose(NSString *jbroot) {
    NSString *manifestPath = ODManifestPath();
    NSString *safeFlag = [jbroot stringByAppendingString:@"/var/mobile/.eksafemode"];
    NSString *safeLink = [jbroot stringByAppendingString:@"/basebin/.safe_mode"];
    NSArray *crashes = ODRecentCrashReports(10);
    BOOL layoutSignature = NO;
    BOOL tweakSignature = NO;
    for (NSDictionary *crash in crashes) {
        layoutSignature |= [crash[@"layoutSignature"] boolValue];
        tweakSignature |= [crash[@"tweakInjectSignature"] boolValue];
    }
    NSDictionary *manifest = ODReplicaStatus(jbroot);
    NSString *recommendation = @"none";
    if (layoutSignature) recommendation = @"layout";
    NSString *manifestStatus = manifest[@"status"];
    BOOL replicaNeedsQuarantine =
        [manifestStatus isEqualToString:@"snapshotted"] ||
        [manifestStatus isEqualToString:@"active"] ||
        [manifestStatus isEqualToString:@"installed"];
    if (tweakSignature && replicaNeedsQuarantine) recommendation = @"quarantine";
    return @{
        @"format": @"odebug-rescue-diagnose-v1",
        @"bootSessionID": ODBootSessionID(),
        @"springBoardPID": @(ODPIDOfName("SpringBoard")),
        @"odebugdPID": @(getpid()),
        @"port4321": @(ODPortOpen(4321)),
        @"port4322": @(ODPortOpen(4322)),
        @"safeFlagExists": @([[NSFileManager defaultManager] fileExistsAtPath:safeFlag]),
        @"safeLinkExists": @([[NSFileManager defaultManager] fileExistsAtPath:safeLink]),
        @"replicaStatus": manifest ?: @{},
        @"crashReports": crashes,
        @"layoutSignature": @(layoutSignature),
        @"tweakInjectSignature": @(tweakSignature),
        @"recommendedAction": recommendation,
        @"manifestPath": manifestPath,
    };
}

static NSString *ODNewPlanID(void) {
    return [NSUUID UUID].UUIDString.lowercaseString;
}

NSDictionary *ODRescueCreatePlan(NSString *jbroot,
                                 NSString *action,
                                 NSString **error) {
    action = action.lowercaseString;
    NSSet *allowedActions = [NSSet setWithObjects:@"layout", @"quarantine", @"rollback", @"safe", nil];
    if (![allowedActions containsObject:action]) {
        if (error) *error = @"action must be layout|quarantine|rollback|safe";
        return nil;
    }
    if (!ODEnsureStateDirectory(error)) return nil;
    NSDictionary *manifest = ODReplicaStatus(jbroot);
    NSString *manifestStatus = manifest[@"status"];
    if ([action isEqualToString:@"quarantine"] &&
        ![manifestStatus isEqualToString:@"snapshotted"] &&
        ![manifestStatus isEqualToString:@"active"] &&
        ![manifestStatus isEqualToString:@"installed"]) {
        if (error) *error = @"quarantine plan requires an active/snapshotted replica manifest";
        return nil;
    }
    if ([action isEqualToString:@"rollback"] &&
        (!manifest || [manifestStatus isEqualToString:@"none"])) {
        if (error) *error = @"rollback plan requires a replica manifest";
        return nil;
    }
    NSDictionary *diagnosis = ODRescueDiagnose(jbroot);
    NSDictionary *plan = @{
        @"format": @"odebug-rescue-plan-v1",
        @"id": ODNewPlanID(),
        @"action": action,
        @"createdAt": ODTimestamp(),
        @"expiresAt": @([[NSDate date] timeIntervalSince1970] + 300),
        @"bootSessionID": ODBootSessionID(),
        @"diagnosis": diagnosis,
        @"status": @"pending",
    };
    if (!ODWriteJSON(ODPlanPath(), plan, error)) return nil;
    return plan;
}

static int ODNoReboot(NSString **detail) {
    if (detail) *detail = @"plan only";
    return 0;
}

NSDictionary *ODRescueApplyPlan(NSString *jbroot,
                                NSString *planID,
                                NSString **detail,
                                NSString **error) {
    NSMutableDictionary *plan = [ODReadJSON(ODPlanPath()) mutableCopy];
    if (!plan || ![plan[@"id"] isEqualToString:planID]) {
        if (error) *error = @"rescue plan id mismatch or plan missing";
        return nil;
    }
    if (![plan[@"status"] isEqualToString:@"pending"]) {
        if (error) *error = @"rescue plan already consumed";
        return nil;
    }
    if ([plan[@"expiresAt"] doubleValue] < [NSDate date].timeIntervalSince1970) {
        if (error) *error = @"rescue plan expired";
        return nil;
    }
    NSString *action = plan[@"action"];
    NSDictionary *result = nil;
    NSString *actionDetail = nil;
    if ([action isEqualToString:@"layout"]) {
        result = ODLayoutClean(ODLayoutCacheDirectories(jbroot), ODLayoutCacheFileNames(),
                               ODTimestamp(), ODNoReboot);
        if ([result[@"errors"] count]) {
            if (error) *error = [result[@"errors"] componentsJoinedByString:@"; "];
            return nil;
        }
        actionDetail = [NSString stringWithFormat:@"moves=%lu",
            (unsigned long)[result[@"moves"] count]];
    } else if ([action isEqualToString:@"quarantine"]) {
        result = ODReplicaQuarantine(jbroot, &actionDetail, error);
        if (!result) return nil;
    } else if ([action isEqualToString:@"rollback"]) {
        result = ODReplicaRollback(jbroot, &actionDetail, error);
        if (!result) return nil;
    } else if ([action isEqualToString:@"safe"]) {
        NSString *flag = [jbroot stringByAppendingString:@"/var/mobile/.eksafemode"];
        [[NSFileManager defaultManager] createDirectoryAtPath:
            [flag stringByDeletingLastPathComponent]
            withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *body = [NSString stringWithFormat:@"ODebug rescue plan %@ %@\n",
                          planID, ODISODate(nil)];
        if (![body writeToFile:flag atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
            if (error) *error = @"cannot write safe-mode flag";
            return nil;
        }
        actionDetail = flag;
    }
    plan[@"status"] = @"applied";
    plan[@"appliedAt"] = ODTimestamp();
    plan[@"actionDetail"] = actionDetail ?: @"";
    if (!ODWriteJSON(ODPlanPath(), plan, error)) return nil;
    if (detail) *detail = actionDetail ?: action;
    ODAppendJournal(@{@"event": @"apply", @"plan": plan});
    return plan;
}
