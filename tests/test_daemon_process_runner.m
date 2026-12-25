// Host-only tests for ODDaemonProcessRunner: real child processes on macOS, no device access.
#import <Foundation/Foundation.h>
#import "ODDaemonProcessRunner.h"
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

static NSDictionary *run(NSString *exe, NSArray<NSString *> *args, BOOL merge, NSTimeInterval timeout, NSUInteger cap, NSString **err) {
    return ODRunProcess(exe, args, nil, merge, timeout, cap, nil, err);
}

int main(int argc, char **argv) { @autoreleasepool {
    (void)argc; (void)argv;
    NSString *err = nil;
    NSDictionary *r = nil;

    // --- echo, normal exit, separate streams ---
    r = run(@"/bin/echo", @[@"hello"], NO, 5, 4096, &err);
    expect(r != nil && err == nil, [@"echo failed: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"exit_code"] intValue] == 0 && [r[@"signal"] intValue] == 0, @"echo exit code 0, no signal");
    expect([r[@"output"] isEqual:@"hello\n"], [@"echo output: " stringByAppendingString:r[@"output"] ?: @"nil"]);
    expect([r[@"stderr"] isEqual:@""], @"echo stderr empty");
    expect(![r[@"timed_out"] boolValue] && ![r[@"cancelled"] boolValue] && ![r[@"truncated"] boolValue], @"echo flags clean");
    expect([r[@"duration_ms"] doubleValue] >= 0 && [r[@"duration_ms"] doubleValue] < 5000, @"duration_ms sane");

    r = run(@"/bin/sh", @[@"-c", @"echo out; echo err >&2"], NO, 5, 4096, &err);
    expect(r != nil && [r[@"output"] isEqual:@"out\n"] && [r[@"stderr"] isEqual:@"err\n"], [NSString stringWithFormat:@"separate streams: %@", r]);
    expect(![r[@"truncated"] boolValue], @"separate streams not truncated");

    r = run(@"/bin/sh", @[@"-c", @"echo out; echo err >&2"], YES, 5, 4096, &err);
    expect(r != nil && [r[@"stderr"] isEqual:@""], @"merged stderr field empty");
    expect([r[@"output"] containsString:@"out\n"] && [r[@"output"] containsString:@"err\n"], [@"merged output: " stringByAppendingString:r[@"output"] ?: @"nil"]);
    expect(![r[@"truncated"] boolValue], @"merged output not truncated");

    // --- non-zero exit code ---
    r = run(@"/bin/sh", @[@"-c", @"exit 3"], NO, 5, 4096, &err);
    expect(r != nil && [r[@"exit_code"] intValue] == 3 && [r[@"signal"] intValue] == 0, @"exit code 3");
    expect(![r[@"timed_out"] boolValue] && ![r[@"cancelled"] boolValue], @"non-zero exit is not a timeout");

    // --- killed by signal ---
    r = run(@"/bin/sh", @[@"-c", @"kill -9 $$"], NO, 5, 4096, &err);
    expect(r != nil && [r[@"exit_code"] intValue] == -1 && [r[@"signal"] intValue] == 9, [NSString stringWithFormat:@"signal exit: %@", r]);
    expect(![r[@"timed_out"] boolValue] && ![r[@"cancelled"] boolValue], @"signal exit flags clean");

    // --- stdin is /dev/null: cat must return immediately without input ---
    r = run(@"/bin/cat", @[], NO, 3, 4096, &err);
    expect(r != nil && [r[@"exit_code"] intValue] == 0 && [r[@"output"] length] == 0, [NSString stringWithFormat:@"cat with /dev/null stdin: %@", r]);
    expect([r[@"duration_ms"] doubleValue] < 2500, @"cat did not wait for stdin");

    // --- timeout kills the child and keeps partial output ---
    r = run(@"/bin/sh", @[@"-c", @"echo before; sleep 5"], YES, 0.4, 4096, &err);
    expect(r != nil && [r[@"timed_out"] boolValue] && ![r[@"cancelled"] boolValue], [NSString stringWithFormat:@"timeout flags: %@", r]);
    expect([r[@"exit_code"] intValue] == -1 && [r[@"signal"] intValue] == 9, @"timeout reported as SIGKILL");
    expect([r[@"output"] containsString:@"before"], [@"timeout partial output: " stringByAppendingString:r[@"output"] ?: @"nil"]);
    expect([r[@"duration_ms"] doubleValue] < 2500, [NSString stringWithFormat:@"timeout returned promptly: %@", r[@"duration_ms"]]);

    // --- cooperative cancellation ---
    __block int cancelCalls = 0;
    r = ODRunProcess(@"/bin/sh", @[@"-c", @"sleep 5"], nil, NO, 10, 4096, ^BOOL {
        cancelCalls++;
        return cancelCalls > 2;
    }, &err);
    expect(r != nil && [r[@"cancelled"] boolValue] && ![r[@"timed_out"] boolValue], [NSString stringWithFormat:@"cancel flags: %@", r]);
    expect([r[@"exit_code"] intValue] == -1 && [r[@"signal"] intValue] == 9, @"cancel reported as SIGKILL");
    expect([r[@"duration_ms"] doubleValue] < 2500, [NSString stringWithFormat:@"cancel returned promptly: %@", r[@"duration_ms"]]);

    // --- already-cancelled block: child is still spawned then killed; flags say cancelled ---
    r = ODRunProcess(@"/bin/echo", @[@"x"], nil, NO, 5, 4096, ^BOOL { return YES; }, &err);
    expect(r != nil && [r[@"cancelled"] boolValue], @"pre-cancelled run reported cancelled");

    // --- output truncation keeps the prefix and still drains the pipe to exit 0 ---
    NSString *producer = @"i=0; while [ $i -lt 4000 ]; do printf '0123456789'; i=$((i+1)); done";
    r = run(@"/bin/sh", @[@"-c", producer], YES, 10, 1024, &err);
    expect(r != nil && [r[@"exit_code"] intValue] == 0, [NSString stringWithFormat:@"big producer exit: %@", r[@"exit_code"]]);
    expect([r[@"truncated"] boolValue], @"output over cap is truncated");
    expect([r[@"output"] length] == 1024, [NSString stringWithFormat:@"output capped at 1024, got %lu", (unsigned long)[r[@"output"] length]]);
    expect([r[@"output"] hasPrefix:@"0123456789"], @"truncated output keeps prefix");

    // --- no truncation when it fits exactly / zero-byte cap ---
    r = run(@"/bin/sh", @[@"-c", @"printf '0123456789'"], YES, 5, 10, &err);
    expect(r != nil && ![r[@"truncated"] boolValue] && [r[@"output"] isEqual:@"0123456789"], @"exact cap is not truncated");
    r = run(@"/bin/sh", @[@"-c", @"printf '0123456789'"], YES, 5, 0, &err);
    expect(r != nil && [r[@"output"] length] == 0 && [r[@"truncated"] boolValue] && [r[@"exit_code"] intValue] == 0, @"zero cap keeps nothing and reports truncation");

    // --- non-UTF-8 bytes fall back to Latin-1 instead of dropping output ---
    r = run(@"/usr/bin/printf", @[@"\\377\\376"], NO, 5, 4096, &err);
    expect(r != nil && [r[@"exit_code"] intValue] == 0, @"printf binary exit");
    expect([r[@"output"] length] == 2 && [r[@"output"] characterAtIndex:0] == 0xFF && [r[@"output"] characterAtIndex:1] == 0xFE, [NSString stringWithFormat:@"latin-1 fallback: %@", r[@"output"]]);

    // --- environment overrides are merged into the child environment ---
    NSDictionary *env = ODRunProcess(@"/usr/bin/env", @[], @{@"OD_TEST_VAR": @"hello42"}, NO, 5, 65536, nil, &err);
    expect(env != nil && [env[@"exit_code"] intValue] == 0 && [env[@"output"] containsString:@"OD_TEST_VAR=hello42"], @"environment override visible to child");
    expect([env[@"output"] containsString:@"PATH="], @"inherited environment retained");

    // --- launch errors ---
    r = run(@"", @[], NO, 5, 4096, &err);
    expect(r == nil && [err isEqual:@"Empty launch path"], @"empty launch path error");
    err = nil;
    r = run(@"/nonexistent/odebug-no-such-binary", @[], NO, 5, 4096, &err);
    expect(r == nil && [err containsString:@"Executable not found: /nonexistent/odebug-no-such-binary"], [@"missing executable: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    r = run(@"/etc/hosts", @[], NO, 5, 4096, &err);
    expect(r == nil && [err containsString:@"Executable not found"], @"non-executable file rejected before spawn");

    // --- jailbreak path resolution and environment ---
    expect([ODResolvedJailbreakPath(@"") isEqual:@""], @"empty path resolves to empty");
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"od-proc-root-%@", NSUUID.UUID.UUIDString]];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"bin"] withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"usr/lib"] withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createFileAtPath:[root stringByAppendingPathComponent:@"bin/sh"] contents:[NSData data] attributes:nil];
    gJbroot = root;
    expect([ODResolvedJailbreakPath(@"/bin/sh") isEqual:[root stringByAppendingString:@"/bin/sh"]], @"jbroot prefix preferred when file exists there");
    expect([ODResolvedJailbreakPath(@"/bin/absent") isEqual:[root stringByAppendingString:@"/bin/absent"]], @"missing path falls back to jbroot prefix");
    expect([ODResolvedJailbreakPath(@"/etc/hosts") isEqual:@"/etc/hosts"], @"existing real path wins when jbroot copy absent");
    NSDictionary<NSString *, NSString *> *jbEnv = ODJailbreakEnvironment();
    NSArray<NSString *> *pathParts = [jbEnv[@"PATH"] componentsSeparatedByString:@":"];
    expect([pathParts containsObject:[root stringByAppendingString:@"/bin"]], [@"jbroot bin present in PATH: " stringByAppendingString:jbEnv[@"PATH"] ?: @"nil"]);
    expect([pathParts indexOfObject:[root stringByAppendingString:@"/bin"]] < [pathParts indexOfObject:@"/bin"], @"resolved jbroot bin precedes host /bin");
    expect([pathParts containsObject:@"/usr/bin"], @"host paths still present in PATH");
    expect([jbEnv[@"DYLD_LIBRARY_PATH"] isEqual:[root stringByAppendingString:@"/usr/lib"]], @"DYLD_LIBRARY_PATH points at jbroot usr/lib");
    expect([jbEnv[@"DYLD_FALLBACK_LIBRARY_PATH"] isEqual:[root stringByAppendingString:@"/usr/lib"]], @"DYLD_FALLBACK_LIBRARY_PATH mirrors jbroot usr/lib");
    r = ODRunProcess(@"/bin/sh", @[@"-c", @"echo $OD_CHILD"], @{@"OD_CHILD": @"resolved"}, NO, 5, 4096, nil, &err);
    expect(r != nil && [r[@"output"] isEqual:@"resolved\n"], @"explicit overrides still work with jailbreak environment");
    gJbroot = nil;
    [fm removeItemAtPath:root error:NULL];
    NSDictionary<NSString *, NSString *> *plainEnv = ODJailbreakEnvironment();
    expect(plainEnv[@"DYLD_LIBRARY_PATH"] == nil, @"no DYLD_LIBRARY_PATH without distinct jailbreak /usr/lib");

    printf("test_daemon_process_runner: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
