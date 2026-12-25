#import <Foundation/Foundation.h>
#import "ODLogExport.h"

#include <sys/stat.h>

static void ODCheck(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

int main(void) {
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *base = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[NSString stringWithFormat:@"odebug-log-export-%@", NSUUID.UUID.UUIDString]];
        NSError *error = nil;
        ODCheck([fm createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:&error],
                @"create isolated test directory");
        NSDate *stamp = [NSDate dateWithTimeIntervalSince1970:0];
        NSArray<NSString *> *names = ODLogExportManagedNames();
        ODCheck(names.count == 3 && [names[0] isEqualToString:@"odebugd.log"] &&
                [names[1] isEqualToString:@"odebugd.out"] && [names[2] isEqualToString:@"odebugd.err"],
                @"exactly the three managed log names are exposed");

        NSString *missing = [base stringByAppendingPathComponent:@"missing dir"];
        NSString *report = ODLogExportText(missing, 64, stamp, &error);
        ODCheck(report != nil && error == nil, @"missing logs export as placeholders");
        ODCheck([report containsString:@"generated_at_utc: 1970-01-01T00:00:00Z"], @"injected UTC timestamp");
        ODCheck([report containsString:@"===== odebugd.log =====\n[not created]"], @"missing log marker");
        ODCheck([report containsString:@"===== odebugd.out =====\n[not created]"], @"missing out marker");
        ODCheck([report containsString:@"===== odebugd.err =====\n[not created]"], @"missing err marker");
        NSUInteger cleared = 99;
        unsigned long long released = 99;
        error = nil;
        ODCheck(ODLogExportClear(missing, &cleared, &released, &error) && cleared == 0 && released == 0 && !error,
                @"clearing missing logs is a successful no-op");
        ODCheck(ODLogExportText(base, 0, stamp, &error) == nil &&
                [error.domain isEqualToString:ODLogExportErrorDomain] &&
                error.code == ODLogExportErrorInvalidArgument, @"zero tail limit rejected");
        error = nil;
        ODCheck(ODLogExportText(base, 4U * 1024U * 1024U + 1U, stamp, &error) == nil &&
                error.code == ODLogExportErrorInvalidArgument, @"oversized export limit rejected");

        NSString *logs = [base stringByAppendingPathComponent:@"logs with spaces"];
        ODCheck([fm createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:&error],
                @"create device log directory");
        NSString *mainPath = [logs stringByAppendingPathComponent:@"odebugd.log"];
        NSString *outPath = [logs stringByAppendingPathComponent:@"odebugd.out"];
        NSString *errPath = [logs stringByAppendingPathComponent:@"odebugd.err"];
        NSData *mainData = [@"first line\nsecond line\nthird line\n" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *outData = [NSData dataWithBytes:"ok\xe9\n" length:4];
        ODCheck([mainData writeToFile:mainPath atomically:YES] && [outData writeToFile:outPath atomically:YES],
                @"write fixture logs");
        error = nil;
        report = ODLogExportText(logs, 15, stamp, &error);
        ODCheck(report != nil && !error, @"bounded export succeeds");
        ODCheck([report containsString:[NSString stringWithFormat:@"bytes=%lu, truncated=yes",
            (unsigned long)mainData.length]], @"source size and truncation metadata");
        ODCheck([report containsString:@"third line\n"], @"tail keeps the last complete line");
        ODCheck(![report containsString:@"second line"], @"partial leading line discarded when tail starts mid-line");
        ODCheck([report containsString:@"===== odebugd.out (bytes=4, truncated=no) ====="], @"second managed log included");
        ODCheck([report containsString:@"ok\u00e9"], @"Latin-1 fallback preserves legacy log bytes");
        ODCheck([report containsString:@"===== odebugd.err ====="] && [report containsString:@"[not created]"],
                @"absent third log is explicit");
        ODCheck(![report containsString:@"OpenDebugSettings"], @"no unrelated files are exported");

        error = nil;
        ODCheck(ODLogExportClear(logs, &cleared, &released, &error) && !error && cleared == 2 &&
                released == mainData.length + outData.length, @"only existing managed regular files are cleared");
        NSData *empty = [NSData dataWithContentsOfFile:mainPath];
        NSData *emptyOut = [NSData dataWithContentsOfFile:outPath];
        ODCheck(empty.length == 0 && emptyOut.length == 0 && ![fm fileExistsAtPath:errPath],
                @"clear truncates regular files and does not invent missing files");
        report = ODLogExportText(logs, 64, stamp, &error);
        ODCheck(report != nil && [report containsString:@"bytes=0, truncated=no"], @"cleared files report zero bytes");

        NSString *victim = [base stringByAppendingPathComponent:@"victim.txt"];
        NSData *sentinel = [@"do not touch\n" dataUsingEncoding:NSUTF8StringEncoding];
        ODCheck([sentinel writeToFile:victim atomically:YES] && [fm removeItemAtPath:mainPath error:&error] &&
                [fm createSymbolicLinkAtPath:mainPath withDestinationPath:victim error:&error],
                @"install symlink fixture");
        error = nil;
        ODCheck(ODLogExportText(logs, 64, stamp, &error) == nil &&
                [error.domain isEqualToString:ODLogExportErrorDomain] &&
                error.code == ODLogExportErrorNotRegularFile, @"export rejects symlink");
        cleared = 99;
        released = 99;
        error = nil;
        ODCheck(!ODLogExportClear(logs, &cleared, &released, &error) &&
                error.code == ODLogExportErrorNotRegularFile &&
                [NSData dataWithContentsOfFile:victim].length == sentinel.length,
                @"clear rejects symlink without touching its target");

        ODCheck([fm removeItemAtPath:mainPath error:&error] &&
                mkfifo(mainPath.fileSystemRepresentation, 0600) == 0, @"install FIFO fixture");
        error = nil;
        ODCheck(ODLogExportText(logs, 64, stamp, &error) == nil &&
                error.code == ODLogExportErrorNotRegularFile, @"export rejects FIFO without blocking");
        error = nil;
        ODCheck(!ODLogExportClear(logs, &cleared, &released, &error) &&
                error.code == ODLogExportErrorNotRegularFile, @"clear rejects FIFO");

        ODCheck([fm removeItemAtPath:mainPath error:&error] &&
                link(victim.fileSystemRepresentation, mainPath.fileSystemRepresentation) == 0,
                @"install hardlink fixture");
        error = nil;
        ODCheck(ODLogExportText(logs, 64, stamp, &error) == nil &&
                [error.domain isEqualToString:ODLogExportErrorDomain] &&
                error.code == ODLogExportErrorLinkedFile, @"export rejects hardlinked log");
        cleared = 99;
        released = 99;
        error = nil;
        ODCheck(!ODLogExportClear(logs, &cleared, &released, &error) &&
                error.code == ODLogExportErrorLinkedFile &&
                [NSData dataWithContentsOfFile:victim].length == sentinel.length,
                @"clear rejects hardlinked log without truncating its shared inode");
        ODCheck([fm removeItemAtPath:mainPath error:&error], @"remove hardlink fixture");

        ODCheck([fm createSymbolicLinkAtPath:errPath withDestinationPath:victim error:&error] &&
                [mainData writeToFile:mainPath atomically:YES], @"install a later-entry symlink fixture");
        error = nil;
        ODCheck(!ODLogExportClear(logs, &cleared, &released, &error) &&
                error.code == ODLogExportErrorNotRegularFile &&
                [NSData dataWithContentsOfFile:mainPath].length == mainData.length &&
                [NSData dataWithContentsOfFile:victim].length == sentinel.length,
                @"clear validates every managed entry before truncating any file");
        ODCheck([fm removeItemAtPath:base error:&error], @"remove test directory");
        printf("LOG_EXPORT_OK\n");
    }
    return 0;
}
