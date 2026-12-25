// Host-only tests for ODDaemonLogService: fake helper scripts, injected process runner, temp crash dirs.
#import <Foundation/Foundation.h>
#import "ODDaemonLogService.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

NSString *gJbroot = nil;

static NSUInteger checks;
static void expect(BOOL condition, NSString *message) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

static NSDictionary *statusFor(NSDictionary *result, NSString *path) {
    for (NSDictionary *s in result[@"directory_status"]) {
        if ([s[@"path"] isEqual:path]) return s;
    }
    return nil;
}

static NSDictionary *runResult(NSString *output, int exitCode, BOOL truncated, BOOL timedOut) {
    return @{@"output": output ?: @"", @"stderr": @"", @"exit_code": @(exitCode), @"signal": @(exitCode < 0 ? 9 : 0),
             @"timed_out": @(timedOut), @"cancelled": @NO, @"truncated": @(truncated), @"duration_ms": @1.0};
}

int main(void) { @autoreleasepool {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"od-log-tests-%@", NSUUID.UUID.UUIDString]];
    NSError *fsError = nil;
    expect([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fsError], [NSString stringWithFormat:@"mkdir root: %@", fsError]);

    ODDaemonLogService *svc = [[ODDaemonLogService alloc] init];
    expect([ODDaemonLogService sharedService] == [ODDaemonLogService sharedService], @"sharedService is a singleton");
    expect([[ODDaemonLogService sharedService].crashDirectories count] == 3, @"shared default has three crash directories");

    // ================= helper executable checks and real child process =================
    NSString *err = nil;
    NSDictionary *r = nil;
    NSString *missingHelper = [root stringByAppendingPathComponent:@"no-helper"];
    svc.logReaderPath = missingHelper;
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"odebug-logreader helper not installed"], [@"missing helper: " stringByAppendingString:err ?: @"nil"]);

    NSString *notExec = [root stringByAppendingPathComponent:@"not-exec.txt"];
    expect([@"#!/bin/sh\nexit 0\n" writeToFile:notExec atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write non-exec helper");
    chmod(notExec.fileSystemRepresentation, 0644);
    svc.logReaderPath = notExec;
    err = nil;
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"odebug-logreader helper not installed"], @"non-executable helper rejected");

    NSString *fakeHelper = [root stringByAppendingPathComponent:@"fake-logreader"];
    NSString *helperBody = @"#!/bin/sh\nprintf '%s\\n' '{\"timestamp\":\"t1\",\"process\":\"SpringBoard\",\"message\":\"hello\"}' '{\"timestamp\":\"t2\",\"message\":\"world\"}' '{\"_summary\":true,\"count\":2,\"truncated\":false}'\n";
    expect([helperBody writeToFile:fakeHelper atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write fake helper");
    chmod(fakeHelper.fileSystemRepresentation, 0755);
    svc.logReaderPath = fakeHelper;
    r = [svc syslogWithProcess:@"SpringBoard" level:@"error" lastSeconds:0 maxLines:0 error:&err];
    expect(r != nil && err == nil, [@"fake helper run: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"entries"] count] == 2 && [r[@"count"] intValue] == 2, [NSString stringWithFormat:@"two entries: %@", r]);
    expect([r[@"entries"][0][@"message"] isEqual:@"hello"] && [r[@"entries"][1][@"message"] isEqual:@"world"], @"entry order and content preserved");
    expect([r[@"capture_seconds"] intValue] == 5 && [r[@"process"] isEqual:@"SpringBoard"] && [r[@"mode"] isEqual:@"live_stream"], @"capture metadata");
    expect([r[@"truncated"] isEqual:@NO], @"complete capture not truncated");

    // ================= argument construction and clamping via injected runner =================
    __block NSString *seenExe = nil;
    __block NSArray<NSString *> *seenArgs = nil;
    __block NSTimeInterval seenTimeout = 0;
    __block NSUInteger seenMaxBytes = 0;
    __block int runnerCalls = 0;
    NSDictionary *(^recorder)(NSString *, NSArray<NSString *> *, NSTimeInterval, NSUInteger, NSString *__autoreleasing *) =
        ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
            runnerCalls++;
            seenExe = exe; seenArgs = args; seenTimeout = timeout; seenMaxBytes = maxBytes;
            return runResult(@"{\"event\":\"ok\"}\n{\"_summary\":true,\"count\":1,\"truncated\":false}\n", 0, NO, NO);
        };
    svc.processRunner = recorder;

    r = [svc syslogWithProcess:nil level:nil lastSeconds:120 maxLines:99999 error:&err];
    expect(r != nil && runnerCalls == 1, @"runner called once");
    expect([seenExe isEqual:fakeHelper], @"resolved helper path passed to runner");
    expect([seenArgs isEqual:(@[@"--seconds", @"60", @"--max-lines", @"5000"])], [NSString stringWithFormat:@"clamped upper args: %@", seenArgs]);
    expect(fabs(seenTimeout - 70.0) < 0.001 && seenMaxBytes == 4u * 1024u * 1024u, [NSString stringWithFormat:@"timeout/maxBytes: %.1f/%lu", seenTimeout, (unsigned long)seenMaxBytes]);
    expect([r[@"capture_seconds"] intValue] == 60 && [r[@"process"] isEqual:@""], @"clamped capture_seconds and empty process");

    r = [svc syslogWithProcess:@"SpringBoard" level:@"error" lastSeconds:-3 maxLines:-9 error:&err];
    expect(r != nil && [seenArgs isEqual:(@[@"--seconds", @"5", @"--max-lines", @"500", @"--process", @"SpringBoard", @"--level", @"error"])], [NSString stringWithFormat:@"defaults + filters args: %@", seenArgs]);
    expect(fabs(seenTimeout - 15.0) < 0.001, @"default timeout is 5+10");

    r = [svc syslogWithProcess:@"" level:@"all" lastSeconds:10 maxLines:200 error:&err];
    expect(r != nil && [seenArgs isEqual:(@[@"--seconds", @"10", @"--max-lines", @"200"])], [NSString stringWithFormat:@"empty process and level all omitted: %@", seenArgs]);

    // ================= NDJSON parsing branches =================
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"not json\n\n[1,2]\n{\"event\":\"a\"}\n42\n{\"event\":\"b\"}\n{\"_summary\":true,\"count\":2,\"truncated\":false}\n", 0, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"entries"] count] == 2 && [r[@"truncated"] isEqual:@NO], [NSString stringWithFormat:@"non-dict lines ignored: %@", r]);
    expect([r[@"entries"][0][@"event"] isEqual:@"a"] && [r[@"entries"][1][@"event"] isEqual:@"b"], @"only JSON object lines kept");

    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"{\"event\":\"a\"}\n{\"_summary\":true,\"count\":1,\"truncated\":true}\n", 0, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"truncated"] isEqual:@YES] && [r[@"count"] intValue] == 1, @"summary truncated flag propagates");

    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"{\"event\":\"a\"}\n{\"event\":\"b\"}\n{\"_summary\":true,\"count\":7,\"truncated\":false}\n", 0, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"truncated"] isEqual:@YES] && [r[@"count"] intValue] == 2, @"summary count mismatch marks truncated");

    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"{\"event\":\"a\"}\n", 0, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"truncated"] isEqual:@YES] && [r[@"count"] intValue] == 1, @"missing summary keeps entries and marks truncated");

    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"{\"event\":\"a\"}\n{\"_summary\":true,\"count\":1,\"truncated\":false}\n", 0, YES, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"truncated"] isEqual:@YES], @"process-level truncation propagates even with clean summary");

    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"{\"event\":\"a\"}\n{\"_summary\":true,\"count\":1,\"truncated\":false}\n", 2, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"truncated"] isEqual:@YES] && [r[@"count"] intValue] == 1, @"entries survive non-zero exit and flag truncated");

    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"{\"event\":\"a\"}\n{\"_summary\":true,\"count\":1,\"truncated\":false}\n{\"_error\":\"stream ended early\"}\n", 0, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"truncated"] isEqual:@YES] && [r[@"count"] intValue] == 1, @"helper error with entries returns degraded capture");

    // --- error branches ---
    err = nil;
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"{\"_error\":\"OSLogEventLiveStream unavailable\"}\n", 0, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"OSLogEventLiveStream unavailable"], [@"helper _error surfaced: " stringByAppendingString:err ?: @"nil"]);

    err = nil;
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"", 3, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"odebug-logreader exited with status 3"], [@"non-zero exit without entries: " stringByAppendingString:err ?: @"nil"]);

    err = nil;
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"", 0, NO, NO);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"odebug-logreader returned no capture summary"], [@"no entries no summary: " stringByAppendingString:err ?: @"nil"]);

    err = nil;
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return runResult(@"", -1, NO, YES);
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"odebug-logreader timed out after 15 seconds"], [@"timeout message: " stringByAppendingString:err ?: @"nil"]);

    err = nil;
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes;
        if (e) *e = @"launch exploded";
        return nil;
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"launch exploded"], @"launch error forwarded");

    err = nil;
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return nil;
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r == nil && [err isEqual:@"odebug-logreader failed to start"], @"nil run without error message");

    // --- byte truncation cutting a UTF-8 character in the final line: complete entries before it survive ---
    NSMutableData *cut = [[@"{\"event\":\"a\"}\n{\"event\":\"中文\"}\n" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [cut setLength:cut.length - 6];
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return @{@"output": cut, @"exit_code": @0, @"timed_out": @NO, @"truncated": @YES};
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"entries"] count] == 1 && [r[@"truncated"] isEqual:@YES], [NSString stringWithFormat:@"cut utf-8 tail skipped: %@", r]);
    expect([r[@"entries"][0][@"event"] isEqual:@"a"], @"complete entry before cut retained");

    // --- NSData output fully valid ---
    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        (void)exe; (void)args; (void)timeout; (void)maxBytes; (void)e;
        return @{@"output": [@"{\"event\":\"data\"}\n{\"_summary\":true,\"count\":1,\"truncated\":false}\n" dataUsingEncoding:NSUTF8StringEncoding], @"exit_code": @0, @"timed_out": @NO, @"truncated": @NO};
    };
    r = [svc syslogWithProcess:nil level:nil lastSeconds:5 maxLines:100 error:&err];
    expect(r != nil && [r[@"entries"] count] == 1 && [r[@"entries"][0][@"event"] isEqual:@"data"] && [r[@"truncated"] isEqual:@NO], @"NSData output parsed");
    svc.processRunner = nil;
    svc.logReaderPath = nil;

    // ================= crash logs =================
    ODDaemonLogService *crashSvc = [[ODDaemonLogService alloc] init];
    NSString *cr = [root stringByAppendingPathComponent:@"CrashReporter"];
    NSString *retired = [cr stringByAppendingPathComponent:@"Retired"];
    expect([fm createDirectoryAtPath:retired withIntermediateDirectories:YES attributes:nil error:NULL], @"mkdir crash dirs");
    NSString *a = [cr stringByAppendingPathComponent:@"com.example.app-2026-01-01.ips"];
    NSString *b = [cr stringByAppendingPathComponent:@"com.example.app-2026-01-02.crash"];
    NSString *other = [cr stringByAppendingPathComponent:@"other.app-2026-01-01.ips"];
    NSString *notes = [cr stringByAppendingPathComponent:@"notes.txt"];
    NSString *upper = [retired stringByAppendingPathComponent:@"com.example.app-retired.IPS"];
    NSString *dirNamed = [cr stringByAppendingPathComponent:@"com.example.app-dir.ips"];
    expect([@"ips A 中文" writeToFile:a atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write a");
    expect([@"crash B" writeToFile:b atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write b");
    expect([@"other" writeToFile:other atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write other");
    expect([@"notes" writeToFile:notes atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write notes");
    expect([@"retired" writeToFile:upper atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write retired");
    expect([fm createDirectoryAtPath:dirNamed withIntermediateDirectories:NO attributes:nil error:NULL], @"mkdir dir named .ips");
    NSString *dup = [cr stringByAppendingPathComponent:@"com.example.app-dup.ips"];
    expect(link(a.fileSystemRepresentation, dup.fileSystemRepresentation) == 0, @"hardlink duplicate fixture");
    NSString *linkCrash = [cr stringByAppendingPathComponent:@"com.example.app-link.ips"];
    expect(symlink(a.fileSystemRepresentation, linkCrash.fileSystemRepresentation) == 0, @"symlink crash fixture");
    [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1000]} ofItemAtPath:a error:NULL];
    [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:2000]} ofItemAtPath:b error:NULL];
    [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:3000]} ofItemAtPath:other error:NULL];
    [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1500]} ofItemAtPath:upper error:NULL];

    crashSvc.crashDirectories = @[cr, retired];
    err = nil;
    r = [crashSvc crashLogsForBundleId:@"com.example.app" limit:0 error:&err];
    expect(r != nil && err == nil, [@"crash list: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"count"] intValue] == 3 && [r[@"total_matched"] intValue] == 3, [NSString stringWithFormat:@"three matching reports (hardlink deduped, dir/txt/symlink skipped): %@", r[@"reports"]]);
    expect([r[@"reports"][0][@"name"] isEqual:@"com.example.app-2026-01-02.crash"] && [r[@"reports"][1][@"name"] isEqual:@"com.example.app-retired.IPS"] && [r[@"reports"][2][@"name"] isEqual:@"com.example.app-2026-01-01.ips"], [NSString stringWithFormat:@"mtime desc order: %@", [r[@"reports"] valueForKey:@"name"]]);
    expect([r[@"reports"][0][@"date"] longLongValue] == 2000 && [r[@"reports"][1][@"date"] longLongValue] == 1500 && [r[@"reports"][2][@"date"] longLongValue] == 1000, @"date integer seconds");
    expect([r[@"reports"][0][@"size"] longLongValue] == 7, @"size bytes");
    expect([r[@"reports"][0][@"path"] isEqual:b], @"report carries full path");
    expect([r[@"truncated"] isEqual:@NO] && [r[@"partial"] isEqual:@NO] && [r[@"file_errors"] count] == 0, @"clean scan flags");
    expect([r[@"scanned_dirs"] isEqual:(@[cr, retired])], [NSString stringWithFormat:@"scanned dirs: %@", r[@"scanned_dirs"]]);
    expect([r[@"directory_status"] count] == 2 && [statusFor(r, cr)[@"status"] isEqual:@"listed"] && [statusFor(r, retired)[@"status"] isEqual:@"listed"], @"directory status listed");

    r = [crashSvc crashLogsForBundleId:@"com.example.app" limit:1 error:&err];
    expect(r != nil && [r[@"count"] intValue] == 1 && [r[@"total_matched"] intValue] == 3 && [r[@"truncated"] isEqual:@YES], @"limit truncates after sorting");
    expect([r[@"reports"][0][@"name"] isEqual:@"com.example.app-2026-01-02.crash"], @"limit keeps newest");

    r = [crashSvc crashLogsForBundleId:@"other" limit:30 error:&err];
    expect(r != nil && [r[@"count"] intValue] == 1 && [r[@"reports"][0][@"name"] isEqual:@"other.app-2026-01-01.ips"], @"bundle filter prefix");

    r = [crashSvc crashLogsForBundleId:nil limit:30 error:&err];
    expect(r != nil && [r[@"count"] intValue] == 4 && [r[@"reports"][0][@"name"] isEqual:@"other.app-2026-01-01.ips"], [NSString stringWithFormat:@"nil bundle returns all reports: %@", [r[@"reports"] valueForKey:@"name"]]);

    r = [crashSvc crashLogsForBundleId:@"com.no.such" limit:30 error:&err];
    expect(r != nil && [r[@"count"] intValue] == 0 && [r[@"total_matched"] intValue] == 0 && [r[@"truncated"] isEqual:@NO], @"no matches is an empty success");

    // --- missing dirs, non-directory paths, unreadable dirs ---
    NSString *missingDir = [root stringByAppendingPathComponent:@"does-not-exist"];
    NSString *locked = [root stringByAppendingPathComponent:@"locked"];
    expect([fm createDirectoryAtPath:locked withIntermediateDirectories:NO attributes:nil error:NULL], @"mkdir locked");
    expect([@"secret" writeToFile:[locked stringByAppendingPathComponent:@"com.example.app-x.ips"] atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write locked child");
    chmod(locked.fileSystemRepresentation, 0000);
    crashSvc.crashDirectories = @[missingDir, notExec, locked];
    r = [crashSvc crashLogsForBundleId:nil limit:5 error:&err];
    expect(r != nil, [@"scan with bad dirs still returns: " stringByAppendingString:err ?: @"nil"]);
    expect([statusFor(r, missingDir)[@"exists"] isEqual:@NO] && [statusFor(r, missingDir)[@"status"] isEqual:@"missing"], [NSString stringWithFormat:@"missing dir status: %@", statusFor(r, missingDir)]);
    expect([statusFor(r, notExec)[@"exists"] isEqual:@YES] && [statusFor(r, notExec)[@"status"] isEqual:@"not_dir"], [NSString stringWithFormat:@"file-as-dir status: %@", statusFor(r, notExec)]);
    expect([statusFor(r, locked)[@"status"] isEqual:@"unreadable"] && statusFor(r, locked)[@"error"] != nil, [NSString stringWithFormat:@"locked dir status: %@", statusFor(r, locked)]);
    expect([r[@"partial"] isEqual:@YES] && [r[@"count"] intValue] == 0 && [r[@"directory_status"] count] == 3, @"unreadable dir marks partial");
    chmod(locked.fileSystemRepresentation, 0755);

    // --- jailbreak root resolution: jbroot candidate first, logical fallback second ---
    NSString *logical = @"/var/mobile/Library/Logs/CrashReporter";
    NSString *jbCopy = [root stringByAppendingString:logical];
    expect([fm createDirectoryAtPath:jbCopy withIntermediateDirectories:YES attributes:nil error:NULL], @"mkdir jbroot crash dir");
    expect([@"jb report" writeToFile:[jbCopy stringByAppendingPathComponent:@"com.jb.app-1.ips"] atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write jb report");
    gJbroot = root;
    crashSvc.crashDirectories = @[logical];
    r = [crashSvc crashLogsForBundleId:@"com.jb.app" limit:30 error:&err];
    gJbroot = nil;
    expect(r != nil && [r[@"count"] intValue] == 1, [@"jbroot crash report found: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"reports"][0][@"path"] isEqual:[jbCopy stringByAppendingPathComponent:@"com.jb.app-1.ips"]], @"report path uses jbroot candidate");
    expect([r[@"directory_status"] count] == 2, @"two candidates when jbroot prefix differs");
    expect([statusFor(r, jbCopy)[@"status"] isEqual:@"listed"] && [statusFor(r, jbCopy)[@"requested_path"] isEqual:logical], @"jbroot candidate listed with requested_path logical");
    expect([statusFor(r, logical)[@"status"] isEqual:@"missing"] && [statusFor(r, logical)[@"exists"] isEqual:@NO], @"logical fallback reported missing");
    expect([r[@"scanned_dirs"] isEqual:(@[logical])], @"scanned_dirs keeps requested logical dir once");
    expect([r[@"partial"] isEqual:@NO], @"missing fallback candidate does not mark partial");

    // ================= read crash log =================
    err = nil;
    r = [crashSvc crashLogContentAtPath:a error:&err];
    expect(r != nil && err == nil && [r[@"content"] isEqual:@"ips A 中文"] && [r[@"path"] isEqual:a], [NSString stringWithFormat:@"read crash log: %@ err=%@", r, err]);
    err = nil;
    r = [crashSvc crashLogContentAtPath:@"" error:&err];
    expect(r == nil && [err isEqual:@"path is required"], @"empty crash log path rejected");
    err = nil;
    NSString *absent = [root stringByAppendingPathComponent:@"absent.ips"];
    r = [crashSvc crashLogContentAtPath:absent error:&err];
    expect(r == nil && [err hasPrefix:@"Cannot read crash log:"], [@"missing crash log error: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    NSString *binaryCrash = [root stringByAppendingPathComponent:@"binary.ips"];
    const unsigned char ff = 0xFF;
    expect([[NSData dataWithBytes:&ff length:1] writeToFile:binaryCrash atomically:YES], @"write non-utf8 crash fixture");
    r = [crashSvc crashLogContentAtPath:binaryCrash error:&err];
    expect(r == nil && [err hasPrefix:@"Cannot read crash log:"], @"non-UTF-8 crash log reports read error");

    chmod(locked.fileSystemRepresentation, 0755);
    [fm removeItemAtPath:root error:NULL];
    printf("test_daemon_log_service: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
