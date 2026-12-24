#import <Foundation/Foundation.h>
#import "ODLayoutRescue.h"

#include <sys/stat.h>
#include <unistd.h>

static int gRebootCalls = 0;
static int gRebootRC = 0;

static int TestReboot(NSString **detail) {
    gRebootCalls++;
    if (detail) {
        *detail = [NSString stringWithFormat:@"test reboot callback rc=%d", gRebootRC];
    }
    return gRebootRC;
}

static void Require(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static void WriteText(NSString *path, NSString *text) {
    NSError *error = nil;
    Require([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error],
            [NSString stringWithFormat:@"write %@: %@", path, error.localizedDescription]);
}

static NSString *ReadText(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

static void ResetReboot(void) {
    gRebootCalls = 0;
    gRebootRC = 0;
}

int main(void) {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"odebug-layout-%@", [NSUUID UUID].UUIDString]];
        NSString *first = [root stringByAppendingPathComponent:@"first"];
        NSString *second = [root stringByAppendingPathComponent:@"second"];
        Require([fm createDirectoryAtPath:first withIntermediateDirectories:YES attributes:nil error:NULL],
                @"create first fixture directory");
        Require([fm createDirectoryAtPath:second withIntermediateDirectories:YES attributes:nil error:NULL],
                @"create second fixture directory");

        NSArray<NSString *> *names = ODLayoutCacheFileNames();
        for (NSUInteger i = 0; i < names.count; i++) {
            WriteText([first stringByAppendingPathComponent:names[i]],
                      [NSString stringWithFormat:@"cache-%lu", (unsigned long)i]);
        }
        WriteText([first stringByAppendingPathComponent:@"IconState.plist"], @"must-stay");

        NSArray<NSString *> *dirs = @[first];
        NSDictionary *status = ODLayoutStatus(dirs, names);
        Require([status[@"entries"] count] == names.count, @"status finds every known cache file");
        Require([status[@"errors"] count] == 0, @"status has no errors");
        Require(![[[status[@"entries"] valueForKey:@"path"] componentsJoinedByString:@"\n"]
                  containsString:@"IconState.plist"], @"status excludes desktop icon state");

        ResetReboot();
        NSDictionary *clean = ODLayoutClean(dirs, names, @"20261119-120000", TestReboot);
        Require([clean[@"errors"] count] == 0, @"clean succeeds");
        Require([clean[@"moves"] count] == names.count, @"clean moves every cache file");
        Require(gRebootCalls == 1, @"clean calls the userspace reboot callback exactly once");
        for (NSString *name in names) {
            NSString *source = [first stringByAppendingPathComponent:name];
            NSString *backup = [source stringByAppendingString:@".rescue-backup-20261119-120000"];
            Require(![fm fileExistsAtPath:source], @"source path is gone after clean");
            Require([fm fileExistsAtPath:backup], @"timestamp backup exists after clean");
        }
        Require([[ReadText([first stringByAppendingPathComponent:@"IconState.plist"]) copy]
                 isEqualToString:@"must-stay"], @"clean preserves IconState.plist");

        NSString *collisionSource = [second stringByAppendingPathComponent:names[0]];
        WriteText(collisionSource, @"new-content");
        NSString *collisionBackup = [collisionSource stringByAppendingString:
            @".rescue-backup-20261119-120001"];
        WriteText(collisionBackup, @"old-backup");
        ResetReboot();
        clean = ODLayoutClean(@[second], names, @"20261119-120001", TestReboot);
        Require([clean[@"errors"] count] == 0, @"collision clean succeeds");
        Require(gRebootCalls == 1, @"collision clean reboots once");
        Require([ReadText(collisionBackup) isEqualToString:@"old-backup"],
                @"existing backup is preserved verbatim");
        Require([ReadText([collisionSource stringByAppendingString:
                          @".rescue-backup-20261119-120001-2"]) isEqualToString:@"new-content"],
                @"timestamp collision uses a -2 suffix");

        NSString *empty = [root stringByAppendingPathComponent:@"empty"];
        Require([fm createDirectoryAtPath:empty withIntermediateDirectories:YES attributes:nil error:NULL],
                @"create empty fixture directory");
        ResetReboot();
        clean = ODLayoutClean(@[empty], names, @"20261119-120002", TestReboot);
        Require([clean[@"errors"] count] == 0, @"empty clean succeeds as a no-op");
        Require([clean[@"noFiles"] boolValue], @"empty clean reports no files");
        Require(gRebootCalls == 0, @"empty clean does not reboot userspace");

        NSString *partial = [root stringByAppendingPathComponent:@"partial"];
        NSString *blocked = [root stringByAppendingPathComponent:@"blocked"];
        Require([fm createDirectoryAtPath:partial withIntermediateDirectories:YES attributes:nil error:NULL],
                @"create partial fixture directory");
        Require([fm createDirectoryAtPath:blocked withIntermediateDirectories:YES attributes:nil error:NULL],
                @"create blocked fixture directory");
        WriteText([partial stringByAppendingPathComponent:@"RecentAppLayouts.pb.lzfse"], @"move-first");
        NSString *blockedSource = [blocked stringByAppendingPathComponent:@"RecentAppLayouts.pb.lzfse"];
        WriteText(blockedSource, @"must-rollback");
        Require(chflags(blocked.fileSystemRepresentation, UF_IMMUTABLE) == 0,
                @"mark second directory immutable for failure injection");
        ResetReboot();
        clean = ODLayoutClean(@[partial, blocked], names, @"20261119-120003", TestReboot);
        chflags(blocked.fileSystemRepresentation, 0);
        Require([clean[@"errors"] count] > 0, @"move failure is reported");
        Require(gRebootCalls == 0, @"move failure never reboots userspace");
        Require([clean[@"rolledBack"] boolValue], @"successful first move is rolled back");
        Require([ReadText([partial stringByAppendingPathComponent:@"RecentAppLayouts.pb.lzfse"])
                 isEqualToString:@"move-first"], @"rolled back source content is restored");
        Require([ReadText(blockedSource) isEqualToString:@"must-rollback"],
                @"failed source remains untouched");

        NSString *rebootFailure = [root stringByAppendingPathComponent:@"reboot-failure"];
        Require([fm createDirectoryAtPath:rebootFailure withIntermediateDirectories:YES attributes:nil error:NULL],
                @"create reboot-failure directory");
        WriteText([rebootFailure stringByAppendingPathComponent:@"RecentAppLayouts.pb"], @"kept-backup");
        ResetReboot();
        gRebootRC = 7;
        clean = ODLayoutClean(@[rebootFailure], names, @"20261119-120004", TestReboot);
        Require([clean[@"errors"] count] == 0, @"reboot failure is not a move error");
        Require([clean[@"rebootAttempted"] boolValue], @"reboot failure marks attempt");
        Require([clean[@"rebootRC"] intValue] == 7, @"reboot failure reports launch status");
        Require(gRebootCalls == 1, @"reboot failure calls launch callback once");

        Require([fm removeItemAtPath:root error:NULL], @"remove fixture tree");
    }
    puts("layout rescue tests passed");
    return 0;
}
