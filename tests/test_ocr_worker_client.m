// Host-only worker client tests against a deterministic fake worker process (no device, no models).
#import <Foundation/Foundation.h>
#import "ODOCRWorkerClient.h"
#import <unistd.h>
#import <stdlib.h>
#import <math.h>

static NSUInteger checks;
static void expect(BOOL condition, NSString *message) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}
static NSString *gWorker, *gResources;
static ODOCRWorkerClient *newClient(void) {
    return [[ODOCRWorkerClient alloc] initWithWorkerPath:gWorker resources:gResources];
}
static NSDictionary *send(ODOCRWorkerClient *c, NSDictionary *req, NSTimeInterval timeout, BOOL (^cancelled)(void), NSString **err) {
    return [c sendRequest:req timeout:timeout cancelled:cancelled error:err];
}

int main(int argc, char **argv) { @autoreleasepool {
    expect(argc >= 3, @"usage: test_ocr_worker_client <fake-worker> <resources-dir>");
    gWorker = [NSString stringWithUTF8String:argv[1]];
    gResources = [NSString stringWithUTF8String:argv[2]];
    unsetenv("FAKE_OCR_IDLE");
    NSString *err = nil;
    NSDictionary *res = nil;

    // --- missing worker / missing resources ---
    ODOCRWorkerClient *bad = [[ODOCRWorkerClient alloc] initWithWorkerPath:@"/nonexistent/odebug-ocr-worker" resources:gResources];
    res = send(bad, @{@"op": @"ping"}, 2, nil, &err);
    expect(res == nil && [err containsString:@"not installed or not executable"] && bad.workerPID == 0, [@"missing worker: " stringByAppendingString:err ?: @"nil"]);
    ODOCRWorkerClient *noRes = [[ODOCRWorkerClient alloc] initWithWorkerPath:gWorker resources:@"/nonexistent/resources-dir"];
    res = send(noRes, @{@"op": @"ping"}, 2, nil, &err);
    expect(res == nil && [err containsString:@"OCR model resources are missing"] && noRes.workerPID == 0, [@"missing resources: " stringByAppendingString:err ?: @"nil"]);

    // --- invalid request object ---
    ODOCRWorkerClient *c = newClient();
    res = send(c, (NSDictionary *)@[@"not", @"a", @"dict"], 2, nil, &err);
    expect(res == nil && [err containsString:@"must be a JSON object"] && c.workerPID == 0, @"non-dict request rejected without spawning");
    res = send(c, @{@"op": @"ping", @"bad": NSDate.date}, 2, nil, &err);
    expect(res == nil && [err containsString:@"must be a JSON object"] && c.workerPID == 0, @"non-JSON request rejected without spawning");

    // --- spawn, echo, resources argument, reuse ---
    NSDictionary *req = @{@"op": @"echo", @"engine": @"vision", @"nested": @{@"a": @[@1, @2, @"三"]}};
    err = nil;
    res = send(c, req, 3, nil, &err);
    expect(res != nil && err == nil, [@"echo failed: " stringByAppendingString:err ?: @"nil"]);
    expect([res[@"echo"] isEqual:req], @"echoed request matches exactly");
    expect([res[@"resources"] isEqual:gResources], [NSString stringWithFormat:@"resources argument forwarded: %@", res[@"resources"]]);
    pid_t pid1 = c.workerPID;
    expect(pid1 > 0 && [res[@"pid"] intValue] == pid1, @"worker pid reported");
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && [res[@"ok"] isEqual:@YES] && c.workerPID == pid1, @"worker reused across requests");

    // --- stderr noise does not disturb framing ---
    res = send(c, @{@"op": @"noise"}, 3, nil, &err);
    expect(res != nil && [res[@"ok"] isEqual:@YES] && c.workerPID == pid1, @"stderr noise tolerated, worker warm");

    // --- application-level error keeps worker warm ---
    err = nil;
    res = send(c, @{@"op": @"error"}, 3, nil, &err);
    expect(res == nil && [err isEqual:@"boom"] && c.workerPID == pid1, [@"app error surfaces and keeps worker: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"error_obj"}, 3, nil, &err);
    expect(res == nil && [err isEqual:@"OCR worker reported an error"] && c.workerPID == pid1, [@"non-string app error: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && c.workerPID == pid1, @"worker still serves after app errors");

    // --- large but legal response ---
    res = send(c, @{@"op": @"big", @"size": @200000}, 3, nil, &err);
    expect(res != nil && [res[@"blob"] length] == 200000, @"200 KB response accepted");

    // --- malformed / protocol violations kill the worker ---
    err = nil;
    res = send(c, @{@"op": @"malformed"}, 3, nil, &err);
    expect(res == nil && [err containsString:@"malformed JSON"] && c.workerPID == 0, [@"malformed JSON: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"array"}, 3, nil, &err);
    expect(res == nil && [err containsString:@"malformed JSON"] && c.workerPID == 0, [@"non-dict JSON: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"badlen"}, 3, nil, &err);
    expect(res == nil && [err containsString:@"invalid response length (0 bytes)"] && c.workerPID == 0, [@"zero length: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"huge"}, 3, nil, &err);
    expect(res == nil && [err containsString:@"invalid response length (2097152 bytes)"] && c.workerPID == 0, [@"oversized length: " stringByAppendingString:err ?: @"nil"]);

    // --- worker crash surfaces stderr and respawns next time ---
    res = send(c, @{@"op": @"exit"}, 3, nil, &err);
    expect(res == nil && [err containsString:@"exited unexpectedly"] && [err containsString:@"fake worker crash detail"] && c.workerPID == 0, [@"crash: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && c.workerPID > 0 && c.workerPID != pid1, @"fresh worker spawned after crash");

    // --- timeout kills the worker ---
    err = nil;
    res = send(c, @{@"op": @"sleep", @"seconds": @1.0}, 0.2, nil, &err);
    expect(res == nil && [err containsString:@"timed out after 0.2 seconds"] && c.workerPID == 0, [@"timeout: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && c.workerPID > 0, @"worker respawns after timeout");

    // --- cancellation before start and during I/O ---
    err = nil;
    __block NSUInteger cancelCalls = 0;
    res = send(c, @{@"op": @"sleep", @"seconds": @1.0}, 3, ^BOOL{ cancelCalls++; return YES; }, &err);
    expect(res == nil && [err isEqual:@"cancelled"] && cancelCalls == 1, [@"pre-cancel: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    __block NSUInteger polls = 0;
    res = send(c, @{@"op": @"sleep", @"seconds": @2.0}, 3, ^BOOL{ return ++polls >= 3; }, &err);
    expect(res == nil && [err isEqual:@"cancelled"] && polls >= 3, [@"in-flight cancel: " stringByAppendingString:err ?: @"nil"]);
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && c.workerPID > 0, @"worker respawns after cancellation");

    // --- busy lock: concurrent request rejected, first one still completes ---
    __block NSDictionary *slowResult = nil;
    __block NSString *slowError = nil;
    __block BOOL slowStarted = NO;
    dispatch_semaphore_t slowDone = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        slowStarted = YES;
        slowResult = send(c, @{@"op": @"sleep", @"seconds": @0.6}, 3, nil, &slowError);
        dispatch_semaphore_signal(slowDone);
    });
    while (!slowStarted) usleep(1000);
    usleep(150000);
    err = nil;
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res == nil && [err isEqual:@"OCR worker is busy with another request"], [@"busy: " stringByAppendingString:err ?: @"nil"]);
    dispatch_semaphore_wait(slowDone, DISPATCH_TIME_FOREVER);
    expect(slowResult != nil && slowError == nil && [slowResult[@"slept"] isEqual:@0.6], [@"in-flight request completes: " stringByAppendingString:slowError ?: @"nil"]);
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && c.workerPID > 0, @"worker usable after busy rejection");

    // --- explicit shutdown is idempotent; next request respawns ---
    pid_t beforeShutdown = c.workerPID;
    expect(beforeShutdown > 0, @"worker alive before shutdown");
    [c shutdown];
    expect(c.workerPID == 0, @"shutdown clears pid");
    [c shutdown];
    res = send(c, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && c.workerPID > 0 && c.workerPID != beforeShutdown, @"respawn after shutdown");
    [c shutdown];

    // --- idle self-exit is reaped and the next request spawns a new worker ---
    setenv("FAKE_OCR_IDLE", "0.3", 1);
    ODOCRWorkerClient *idleClient = newClient();
    res = send(idleClient, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && idleClient.workerPID > 0, @"idle client initial spawn");
    pid_t idlePid = idleClient.workerPID;
    usleep(800000);
    res = send(idleClient, @{@"op": @"ping"}, 3, nil, &err);
    expect(res != nil && idleClient.workerPID > 0 && idleClient.workerPID != idlePid, [@"idle exit reaped and respawned: " stringByAppendingString:err ?: @"nil"]);
    [idleClient shutdown];
    unsetenv("FAKE_OCR_IDLE");

    printf("OCR worker client host tests passed (%lu assertions)\n", (unsigned long)checks);
    return 0;
} }
