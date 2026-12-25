#import <Foundation/Foundation.h>
#import <objc/runtime.h>

#import "UIKit/UIKit.h"
#import "ODHIDManager.h"
#import "ODScreenManager.h"
#import "TANHookConsole.h"
#import "TANReverseEvidence.h"

extern void TANDebugConsoleEvaluateCommand(int fd, NSString *raw);
extern BOOL TANDebugConsoleEvalExpressionRequiresMainThread(
    NSString *expression);

// This branch is not exercised by `!hook list`; the host test needs only the
// link symbol because the device build obtains the real Substrate function.
void MSHookMessageEx(Class cls, SEL message, IMP imp, IMP *result) {
    if (result != NULL) {
        *result = NULL;
    }
}

void TANVCDumpRegisterDarwinListener(void) {
}

void tan_sendVcDumpToDaemon(NSString *text) {
}

// The evidence-routing test exercises command parsing, not device I/O. These
// host-only stubs keep the test linkable without loading IOHID or UIKit.
static NSUInteger gScreenCaptureCalls = 0;

@implementation ODHIDManager
+ (instancetype)sharedInstance { return nil; }
- (BOOL)tapAtPoint:(CGPoint)point error:(NSString **)error { return NO; }
- (BOOL)swipeFromPoint:(CGPoint)from toPoint:(CGPoint)to
              duration:(NSTimeInterval)durationMs steps:(NSInteger)steps
                 error:(NSString **)error { return NO; }
- (BOOL)longPressAtPoint:(CGPoint)point duration:(NSTimeInterval)durationMs
                   error:(NSString **)error { return NO; }
- (BOOL)dragFromPoint:(CGPoint)from toPoint:(CGPoint)to
         holdDuration:(NSTimeInterval)holdMs moveDuration:(NSTimeInterval)moveMs
                steps:(NSInteger)steps error:(NSString **)error { return NO; }
- (BOOL)dragAlongPoints:(NSArray<NSValue *> *)points
           holdDuration:(NSTimeInterval)holdMs
           moveDuration:(NSTimeInterval)moveMs
                  steps:(NSInteger)steps
                  error:(NSString **)error { return NO; }
- (BOOL)doubleTapAtPoint:(CGPoint)point
              intervalMs:(NSTimeInterval)intervalMs
                   error:(NSString **)error { return NO; }
- (BOOL)pressButton:(ODHIDButton)button
          durationMs:(NSTimeInterval)durationMs
               error:(NSString **)error { return NO; }
- (BOOL)sendText:(NSString *)text
       chunkSize:(NSUInteger)chunkSize
         delayMs:(NSTimeInterval)delayMs
           error:(NSString **)error { return NO; }
- (BOOL)pressKey:(NSString *)keyName
           error:(NSString **)error { return NO; }
- (NSString *)statusText { return @""; }
@end

ODScreenSnapshot ODScreenSnapshotRead(void) {
    return (ODScreenSnapshot){0};
}

NSString *ODScreenOrientationName(UIInterfaceOrientation orientation) {
    return @"unknown";
}

BOOL ODScreenSnapshotInteractionAllowed(
    ODScreenSnapshot snapshot,
    NSString **reason
) {
    return YES;
}

NSString *ODScreenCaptureJPEGToPath(NSString *path, NSError **error) {
    gScreenCaptureCalls++;
    return nil;
}

@implementation UIApplication
+ (UIApplication *)sharedApplication {
    return nil;
}
@end

static void require(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static void evaluate(NSString *command) {
    TANDebugConsoleEvaluateCommand(-1, command);
}

static NSDictionary *record_for_command(NSArray<NSDictionary *> *records,
                                        NSString *command) {
    for (NSDictionary *record in records) {
        if ([record[@"command"] isEqualToString:command]) {
            return record;
        }
    }
    return nil;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        require(argc == 2, @"expected evidence directory");
        setenv("ODEBUG_RE_EVIDENCE_DIR", argv[1], 1);

        require(
            TANDebugConsoleEvalExpressionRequiresMainThread(
                @"[[UIView alloc] init]"),
            @"UIKit object construction must require the main thread");
        require(
            TANDebugConsoleEvalExpressionRequiresMainThread(
                @"[[UIApplication sharedApplication] windows]"),
            @"UIApplication window access must require the main thread");
        require(
            TANDebugConsoleEvalExpressionRequiresMainThread(
                @"[[NSUserDefaults standardUserDefaults] "
                 "persistentDomainForName:@\"com.example\"]"),
            @"preference reads must be rejected before eval");
        require(
            !TANDebugConsoleEvalExpressionRequiresMainThread(
                @"[NSObject description]"),
            @"Foundation-only expression must remain available to eval");
        evaluate(@"!shot");
        require(gScreenCaptureCalls == 1,
                @"screenshot command should execute once");
        evaluate(@"!grep screenshot");
        require(gScreenCaptureCalls == 1,
                @"!grep must filter cached output without replaying !shot");

        evaluate(@"!re evidence begin hook-evidence-output");
        NSString *path = TANREEvidenceCurrentPath();
        require(path.length > 0, @"evidence path should exist");

        evaluate(@"!hook list");
        evaluate(@"!unhook MissingEvidenceTestClass missing:");
        evaluate(@"!re trace list");

        evaluate(@"!re evidence end");

        NSData *data = [NSData dataWithContentsOfFile:path];
        require(data.length > 0, @"evidence JSON should exist");
        NSError *error = nil;
        NSDictionary *document = [NSJSONSerialization
            JSONObjectWithData:data
            options:0
            error:&error];
        require(document != nil,
                [NSString stringWithFormat:@"evidence JSON should parse: %@",
                    error.localizedDescription]);

        NSArray<NSDictionary *> *records = document[@"records"];
        NSDictionary *hookRecord = record_for_command(records, @"!hook list");
        require(hookRecord != nil, @"hook command should be recorded");
        NSString *hookOutput = hookRecord[@"output"];
        require(hookOutput.length > 0,
                @"hook command output should be copied into its evidence record");

        NSDictionary *unhookRecord =
            record_for_command(records, @"!unhook MissingEvidenceTestClass missing:");
        require(unhookRecord != nil, @"unhook command should be recorded");
        require([unhookRecord[@"output"]
                    containsString:@"MissingEvidenceTestClass"],
                @"unhook output should be copied into its evidence record");

        NSDictionary *traceRecord =
            record_for_command(records, @"!re trace list");
        require(traceRecord != nil, @"trace rewrite should keep the input command");
        require([traceRecord[@"output"] containsString:@"无活跃 hook"],
                @"trace rewrite output should be copied into its evidence record");

        NSDictionary *endRecord =
            record_for_command(records, @"!re evidence end");
        require(endRecord != nil, @"evidence end should be recorded");
        NSString *endOutput = endRecord[@"output"];
        require(endOutput.length > 0,
                @"evidence end summary should survive session teardown");
        require([endOutput containsString:@"证据会话已结束"],
                @"evidence end record should contain the final summary");

        NSNumber *outputBytes = document[@"outputBytes"];
        require(outputBytes.unsignedLongLongValue > 0,
                @"evidence document should report non-zero output bytes");
    }
    puts("hook evidence output tests passed");
    return 0;
}
