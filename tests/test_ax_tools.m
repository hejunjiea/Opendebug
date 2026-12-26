// Host-only AX behavior tests: no UIKit, HID, private frameworks, or device access.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "ODAXTools.h"
#import <math.h>
#import <unistd.h>

static NSUInteger checks;
static void expect(BOOL condition, NSString *message) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}
static NSDictionary *rect(double x, double y, double w, double h) {
    return @{@"x": @(x), @"y": @(y), @"width": @(w), @"height": @(h)};
}
static NSDictionary *node(NSString *text, NSString *type, NSDictionary *frame) {
    return @{@"text": text, @"type": type, @"frame": frame, @"clickable": @([type isEqual:@"control"])};
}
static NSArray *fixture(void) {
    return @[
        @{@"label": @"Save", @"identifier": @"save.primary", @"title": @"SAVE TITLE", @"value": @"commit", @"aliases": @[@"Alias", @"Save", @7], @"type": @"control", @"frame": rect(-10, 10, 40, 40)},
        node(@"Save Later", @"control", rect(40, 60, 20, 20)),
        node(@"Save caption", @"element", rect(5, 100, 30, 10)),
        node(@"Container", @"element", rect(0, 0, 100, 200)),
        node(@"Nested", @"control", rect(10, 20, 10, 10)),
        node(@"Offscreen", @"control", rect(150, 250, 10, 10)),
        @{@"text": @"Hidden", @"frame": rect(10, 10, 10, 10), @"hidden": @YES},
        @{@"text": @"Broken", @"frame": rect(0, 0, -2, 10)}
    ];
}

@interface MockAXBackend : NSObject <ODAXBackend>
@property(nonatomic, copy) NSArray *nodes;
@property(nonatomic, copy) NSArray<NSArray *> *sequence;
@property(nonatomic, copy) NSString *failure;
@property(nonatomic) BOOL activationFails;
@property(nonatomic) BOOL raises;
@property(nonatomic) BOOL truncated;
@property(nonatomic) BOOL enabled;
@property(nonatomic) BOOL priorEnabled;
@property(nonatomic) BOOL activated;
@property(nonatomic) NSUInteger activations;
@property(nonatomic) NSUInteger restores;
@property(nonatomic) NSUInteger queries;
@property(nonatomic) NSUInteger toggles;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *queryTimes;
@end
@implementation MockAXBackend
- (instancetype)init {
    if ((self = [super init])) { _nodes = fixture(); _queryTimes = [NSMutableArray array]; }
    return self;
}
- (BOOL)activate:(NSString **)error {
    self.activations++;
    if (self.activationFails) { if (error) *error = @"mock activation failed"; return NO; }
    self.priorEnabled = self.enabled; self.activated = YES;
    if (!self.enabled) { self.enabled = YES; self.toggles++; }
    return YES;
}
- (NSArray *)elementsWithMaxDepth:(NSUInteger)depth error:(NSString **)error {
    expect(![NSThread isMainThread], @"backend executes off main thread");
    expect(depth <= 64, @"backend depth remains bounded");
    self.queries++; [self.queryTimes addObject:@(NSProcessInfo.processInfo.systemUptime)];
    if (self.raises) [NSException raise:@"MockAXFailure" format:@"backend exception"];
    if (self.failure || self.truncated) { if (error) *error = self.failure ?: @"mock AX traversal truncated"; return nil; }
    if (self.sequence.count) return self.sequence[MIN(self.queries - 1, self.sequence.count - 1)];
    return self.nodes;
}
- (void)restore {
    self.restores++;
    if (self.activated && self.enabled != self.priorEnabled) { self.enabled = self.priorEnabled; self.toggles++; }
    self.activated = NO;
}
- (NSDictionary *)diagnostics {
    return @{@"screen_bounds": rect(0, 0, 100, 200), @"truncated": @(self.truncated), @"enabled": @(self.enabled)};
}
@end

// Satisfy ODAXSession's sharedSession reference without linking the iOS runtime.
@implementation ODAXRuntime
+ (instancetype)sharedRuntime { static id instance; static dispatch_once_t once; dispatch_once(&once, ^{ instance = [self new]; }); return instance; }
- (BOOL)activate:(NSString **)error { if (error) *error = @"host runtime stub"; return NO; }
- (NSArray *)elementsWithMaxDepth:(NSUInteger)depth error:(NSString **)error { if (error) *error = @"host runtime stub"; return nil; }
- (void)restore {}
- (NSDictionary *)diagnostics { return @{@"screen_bounds": rect(0, 0, 100, 200)}; }
@end

static ODAXSession *sessionFor(MockAXBackend *backend) { return [[ODAXSession alloc] initWithBackend:backend idleTimeout:0.04]; }
static ODResult *run(NSString *name, NSDictionary *params, ODRequest *request, ODAXSession *session) {
    return ODAXExecuteTool(name, params, request, session, ^BOOL(double x, double y, NSString **error) { return YES; });
}
static ODRequest *requestFor(NSString *name) {
    return [[ODRequest alloc] initWithCapability:name params:@{} requestID:NSUUID.UUID.UUIDString entry:ODEntryMCP timeout:10];
}
static void noLease(ODAXSession *session, NSString *message) { expect([[session diagnostics][@"leases"] unsignedIntegerValue] == 0, message); }

static void testCompactAndMatch(void) {
    NSArray *all = ODAXCompactElements(fixture(), rect(0, 0, 100, 200));
    expect(all.count == 8, @"compact preserves tree nodes for visible_only false");
    NSDictionary *first = all[0], *r = first[@"visible_rect"], *point = first[@"tap_point"];
    expect([first[@"text"] isEqual:@"Save"], @"label becomes canonical text");
    expect([r isEqual:rect(0, 10, 30, 40)], @"frame clips to screen points");
    expect([point[@"x"] doubleValue] == 15 && [point[@"y"] doubleValue] == 30, @"tap uses clipped center");
    expect([first[@"aliases"] containsObject:@"save.primary"] && [first[@"aliases"] containsObject:@"commit"], @"identifier/value retained as aliases");
    expect([NSSet setWithArray:first[@"aliases"]].count == [first[@"aliases"] count], @"aliases deduplicated");
    expect(all[5][@"tap_point"] == nil && all[6][@"tap_point"] == nil && all[7][@"tap_point"] == nil, @"offscreen hidden invalid nodes have no tap point");
    expect(ODAXMatchingElements(all, @{@"text": @"sAvE"}).count == 3, @"contains is case insensitive");
    expect(ODAXMatchingElements(all, @{@"text": @"save", @"match": @"exact"}).count == 0, @"exact is case sensitive");
    expect(ODAXMatchingElements(all, @{@"text": @"Alias", @"match": @"exact"}).count == 1, @"exact matches alternate alias");
    expect(ODAXMatchingElements(all, @{@"text": @"does not exist", @"identifier": @"save.primary"}).count == 1, @"identifier takes priority over text");
    expect(ODAXMatchingElements(all, @{@"identifier": @"SAVE.PRIMARY"}).count == 0, @"identifier exact case sensitive");
    expect(ODAXMatchingElements(all, @{@"text": @"save", @"role": @"element"}).count == 1, @"role filters match type");
    expect(ODAXMatchingElements(all, @{@"role": @"control"}).count == 3, @"role-only matcher excludes invisible nodes");
    expect([ODAXElementSummary(first)[@"rect"] isEqual:r], @"summary rect is visible clipped rect");
    expect(ODAXCompactElements(fixture(), @{}).count == 0, @"invalid screen bounds do not invent geometry");
    NSArray *bad = @[@{@"text": @"bool", @"frame": @{@"x": @YES, @"y": @0, @"width": @10, @"height": @10}}, @{@"text": @"nan", @"frame": rect(NAN, 0, 10, 10)}];
    for (NSDictionary *item in ODAXCompactElements(bad, rect(0, 0, 100, 200))) expect(item[@"tap_point"] == nil, @"malformed geometry has no tap point");
}

static void testNativeTypeClassification(void) {
    expect([ODAXClassifyElementType(@9) isEqual:@"button"], @"legacy numeric button remains mapped");
    expect([ODAXClassifyElementType(@48) isEqual:@"textField"], @"legacy numeric text-field contract remains stable");
    expect([ODAXClassifyElementType(@999) isEqual:@"element"], @"unknown numeric type degrades conservatively");
    expect([ODAXClassifyElementType(nil) isEqual:@"element"], @"missing native type degrades conservatively");
    expect([ODAXClassifyElementType(@YES) isEqual:@"element"], @"boolean is not treated as a native type");
    expect([ODAXClassifyElementType(@"UISwitch") isEqual:@"switch"], @"UIKit switch identified");
    expect([ODAXClassifyElementType(@"_UITableCellAccessoryButton") isEqual:@"button"], @"table accessory button identified");
    expect([ODAXClassifyElementType(@"PSTableCell") isEqual:@"cell"], @"preference row identified");
    expect([ODAXClassifyElementType(@"PSSwitchTableCell") isEqual:@"cell"], @"switch row is a selectable cell; child switch keeps switch type");
    expect([ODAXClassifyElementType(@"PSUIAppleAccountCell") isEqual:@"cell"], @"apple-account row identified");
    expect([ODAXClassifyElementType(@"AXButton") isEqual:@"button"], @"AX-prefixed native role normalized");
    for (NSString *name in @[@"UILabel", @"UITableViewLabel", @"UIButtonLabel", @"UIView", @"UITableView",
                            @"_UITableViewCellSeparatorView", @"UIEditingOverlayGestureView",
                            @"UIInputSetContainerView", @"UIImageView", @"UINavigationBar"]) {
        expect([ODAXClassifyElementType(name) isEqual:@"element"] && !ODAXElementTypeIsClickable(ODAXClassifyElementType(name)), [name stringByAppendingString:@" stays non-actionable"]);
    }
    for (NSString *type in @[@"button", @"switch", @"cell", @"slider", @"segmentedControl", @"textField", @"secureTextField"]) {
        expect(ODAXElementTypeIsClickable(type), [type stringByAppendingString:@" is actionable"]);
    }
    expect(!ODAXElementTypeIsClickable(nil) && !ODAXElementTypeIsClickable(@""), @"missing roles are not actionable");

    NSDictionary *bounds = rect(0, 0, 430, 932);
    NSArray *raw = @[
        @{@"text": @"飞行模式", @"type": @"UISwitch", @"frame": rect(20, 100, 390, 49)},
        @{@"text": @"插件", @"rawType": @"PSTableCell", @"type": @"PSTableCell", @"frame": rect(20, 200, 390, 49)},
        @{@"text": @"chevron", @"type": @"_UITableCellAccessoryButton", @"frame": rect(377, 215, 13, 17)},
        @{@"text": @"设置", @"type": @"UILabel", @"frame": rect(20, 60, 73, 43)},
        @{@"text": @"分隔", @"type": @"_UITableViewCellSeparatorView", @"frame": rect(20, 150, 390, 1)}
    ];
    NSArray *compact = ODAXCompactElements(raw, bounds);
    expect([compact[0][@"type"] isEqual:@"control"] && [compact[0][@"clickable"] boolValue], @"native switch becomes actionable control");
    expect([compact[1][@"type"] isEqual:@"control"] && [compact[1][@"rawType"] isEqual:@"PSTableCell"], @"native row becomes actionable control while raw type is preserved");
    expect([compact[2][@"type"] isEqual:@"control"], @"native accessory button becomes actionable control");
    expect([compact[3][@"type"] isEqual:@"element"] && ![compact[3][@"clickable"] boolValue], @"static label stays non-actionable");
    expect([compact[4][@"type"] isEqual:@"element"], @"separator view stays non-actionable");
    expect(ODAXMatchingElements(compact, @{@"role": @"control"}).count == 3, @"clickable role includes native switch, cell and accessory button");
    expect(ODAXMatchingElements(compact, @{@"role": @"element"}).count == 2, @"text and separator remain elements");
    NSArray *explicit = ODAXCompactElements(@[@{@"text": @"disabled", @"type": @"switch", @"clickable": @NO, @"frame": rect(0, 0, 10, 10)}], bounds);
    expect([explicit[0][@"type"] isEqual:@"element"] && ![explicit[0][@"clickable"] boolValue], @"explicit non-clickable hint is not overridden");
}

static void testListAndPoint(void) {
    MockAXBackend *b = [MockAXBackend new]; ODAXSession *s = sessionFor(b);
    ODResult *r = run(@"get_ui_elements", @{}, nil, s);
    expect(r.isSuccess && [r.payload[@"count"] integerValue] == 5, @"query defaults to visible elements");
    expect([r.payload[@"coordinate_space"] isEqual:@"points"], @"query declares points");
    expect([r.payload[@"elements"] count] == [r.payload[@"count"] unsignedIntegerValue], @"query count agrees with elements");
    expect(r.payload[@"debug"] == nil, @"diagnostics opt in");
    r = run(@"get_ui_elements", @{@"visible_only": @NO}, nil, s);
    expect(r.isSuccess && [r.payload[@"count"] integerValue] == 8, @"visible_only false includes nonvisible");
    r = run(@"get_ui_elements", @{@"clickable_only": @YES}, nil, s);
    expect([r.payload[@"count"] integerValue] == 3, @"clickable_only filters controls");
    r = run(@"get_ui_elements", @{@"limit": @2, @"max_elements": @3, @"debug": @YES}, nil, s);
    expect([r.payload[@"count"] integerValue] == 2 && [r.payload[@"truncated"] boolValue], @"limit enforces cap and reports truncation");
    expect([r.payload[@"debug"] isKindOfClass:NSDictionary.class], @"debug contains structured diagnostics");
    r = run(@"get_ui_elements", @{@"max_elements": @1}, nil, s);
    expect([r.payload[@"elements"] count] == 1, @"max_elements enforced");
    r = run(@"get_element_at_point", @{@"x": @15, @"y": @25}, nil, s);
    expect(r.isSuccess && [r.payload[@"element"][@"text"] isEqual:@"Nested"], @"point selects smallest containing visible rectangle");
    expect([r.payload[@"coordinate_space"] isEqual:@"points"], @"point result declares points");
    r = run(@"get_element_at_point", @{@"x": @120, @"y": @220}, nil, s);
    expect(r.isSuccess && r.payload[@"element"] == NSNull.null, @"point no-hit is successful null");
    noLease(s, @"list and point release leases"); [s restoreIfIdle];
    expect(b.activations == 1 && b.restores == 1 && !b.enabled, @"shared session activates once and restores");
}

static void testTap(void) {
    MockAXBackend *b = [MockAXBackend new]; ODAXSession *s = sessionFor(b); __block NSUInteger taps = 0;
    __block double x = -1, y = -1;
    ODAXTapHandler tap = ^BOOL(double px, double py, NSString **error) { taps++; x = px; y = py; return YES; };
    ODResult *r = ODAXExecuteTool(@"tap_element", @{@"text": @"Save", @"index": @1}, nil, s, tap);
    expect(r.isSuccess && [r.payload[@"tapped"] boolValue] && taps == 1 && x == 50 && y == 70, @"tap index chooses second candidate center");
    expect([r.payload[@"matched_count"] integerValue] == 3 && [r.payload[@"index"] integerValue] == 1, @"tap includes count and selected index");
    r = ODAXExecuteTool(@"tap_element", @{@"identifier": @"save.primary", @"text": @"missing"}, nil, s, tap);
    expect(r.isSuccess && x == 15 && y == 30, @"tap identifier priority and clipped point");
    r = ODAXExecuteTool(@"tap_element", @{@"text": @"missing"}, nil, s, tap);
    expect(r.code == ODCodeNotFound && ![r.payload[@"tapped"] boolValue] && taps == 2, @"no match never dispatches tap");
    for (NSNumber *index in @[@(-1), @99]) {
        r = ODAXExecuteTool(@"tap_element", @{@"text": @"Save", @"index": index}, nil, s, tap);
        expect(r.code == ODCodeInvalidArgument && taps == 2, @"out of range index never taps");
    }
    r = ODAXExecuteTool(@"tap_element", @{@"text": @"Save"}, nil, s, ^BOOL(double px, double py, NSString **error) { if (error) *error = @"mock HID failed"; return NO; });
    expect(r.code == ODCodeFailed && ![r.payload[@"tapped"] boolValue], @"actual tap failure propagates");
    r = ODAXExecuteTool(@"tap_element", @{@"text": @"Save"}, nil, s, ^BOOL(double px, double py, NSString **error) { [NSException raise:@"MockTap" format:@"tap threw"]; return NO; });
    expect(r.code == ODCodeFailed, @"tap exception becomes structured failure");
    noLease(s, @"tap failure and exception finally release"); [s restoreIfIdle];
}

static void testValidation(void) {
    MockAXBackend *b = [MockAXBackend new]; ODAXSession *s = sessionFor(b);
    NSArray *invalid = @[
        @[@"tap_element", @{}], @[@"wait_for_element", @{@"text": @"", @"identifier": @"", @"role": @""}],
        @[@"wait_for_disappear", @{}], @[@"tap_element", @{@"text": @7}],
        @[@"get_element_at_point", @{@"x": @1}], @[@"get_element_at_point", @{@"x": @YES, @"y": @2}],
        @[@"get_element_at_point", @{@"x": @(INFINITY), @"y": @2}],
        @[@"get_ui_elements", @{@"visible_only": @1}], @[@"get_ui_elements", @{@"clickable_only": @"yes"}],
        @[@"get_ui_elements", @{@"debug": NSNull.null}], @[@"get_ui_elements", @{@"limit": @1.5}],
        @[@"get_ui_elements", @{@"max_elements": @YES}], @[@"tap_element", @{@"text": @"Save", @"index": @0.5}],
        @[@"wait_for_element", @{@"text": @"Save", @"timeout_ms": @"100"}],
        @[@"wait_for_element", @{@"text": @"Save", @"interval_ms": @(NAN)}]
    ];
    for (NSArray *item in invalid) expect(run(item[0], item[1], nil, s).code == ODCodeInvalidArgument, [@"invalid params: " stringByAppendingString:[item description]]);
    expect(b.activations == 0 && b.queries == 0, @"invalid arguments fail before backend activation");
    expect(run(@"unknown_ax_tool", @{}, nil, s).status == ODResultStatusUnsupported, @"unknown tool unsupported");
}

static void testWait(void) {
    MockAXBackend *b = [MockAXBackend new]; ODAXSession *s = sessionFor(b);
    b.sequence = @[@[], fixture()];
    ODResult *r = run(@"wait_for_element", @{@"text": @"Alias", @"timeout_ms": @500, @"interval_ms": @1}, nil, s);
    expect(r.isSuccess && [r.payload[@"found"] boolValue] && b.queries == 2, @"wait appearance succeeds after second snapshot");
    expect([b.queryTimes[1] doubleValue] - [b.queryTimes[0] doubleValue] >= 0.085, @"poll interval clamped to at least 100ms");
    expect(b.activations == 1 && b.restores == 0, @"whole wait holds one activation lease");
    noLease(s, @"appearance releases lease"); [s restoreIfIdle];
    b = [MockAXBackend new]; s = sessionFor(b); b.sequence = @[fixture(), @[]];
    r = run(@"wait_for_disappear", @{@"text": @"Save", @"timeout_ms": @500, @"interval_ms": @100}, nil, s);
    expect(r.isSuccess && [r.payload[@"disappeared"] boolValue], @"wait disappearance succeeds on confirmed empty snapshot"); [s restoreIfIdle];
    for (NSString *name in @[@"wait_for_element", @"wait_for_disappear"]) {
        b = [MockAXBackend new]; s = sessionFor(b);
        NSString *key = [name isEqual:@"wait_for_element"] ? @"found" : @"disappeared";
        r = run(name, @{@"text": [key isEqual:@"found"] ? @"missing" : @"Save", @"timeout_ms": @40, @"interval_ms": @100}, nil, s);
        expect(r.code == ODCodeTimeout && [r.payload[key] isEqual:@NO], @"wait timeout includes explicit false state");
        noLease(s, @"timeout releases lease"); [s restoreIfIdle];
    }
    for (NSNumber *timeout in @[@0, @(-1)]) {
        b = [MockAXBackend new]; s = sessionFor(b); b.sequence = @[@[], fixture()];
        r = run(@"wait_for_element", @{@"text": @"Save", @"timeout_ms": timeout, @"interval_ms": @100}, nil, s);
        expect(r.isSuccess && b.queries == 2, @"timeout <= zero uses positive default"); [s restoreIfIdle];
    }
    b = [MockAXBackend new]; s = sessionFor(b); b.sequence = @[@[], fixture()];
    r = run(@"wait_for_element", @{@"text": @"Save"}, nil, s);
    expect(r.isSuccess && [b.queryTimes[1] doubleValue] - [b.queryTimes[0] doubleValue] >= 0.45, @"default interval is 500ms"); [s restoreIfIdle];
}

static void testFailuresCancellationAndLeases(void) {
    for (NSUInteger mode = 0; mode < 3; mode++) {
        MockAXBackend *b = [MockAXBackend new]; ODAXSession *s = sessionFor(b);
        if (mode == 0) b.failure = @"AX backend unavailable"; else if (mode == 1) b.truncated = YES; else b.raises = YES;
        ODResult *r = run(@"wait_for_disappear", @{@"text": @"Save", @"timeout_ms": @100}, nil, s);
        expect(!r.isSuccess && ![r.payload[@"disappeared"] boolValue], @"error/truncation/exception is not disappearance evidence");
        noLease(s, @"query failures release lease"); [s restoreIfIdle]; expect(b.restores == 1, @"failure idle restore");
    }
    MockAXBackend *b = [MockAXBackend new]; ODAXSession *s = sessionFor(b); b.activationFails = YES;
    expect(!run(@"get_ui_elements", @{}, nil, s).isSuccess, @"activation failure is not successful query");
    noLease(s, @"activation failure does not leak lease");
    b = [MockAXBackend new]; s = sessionFor(b); ODRequest *req = requestFor(@"wait_for_element"); [req cancel];
    expect(run(@"wait_for_element", @{@"text": @"missing"}, req, s).code == ODCodeCancelled && b.activations == 0, @"pre-cancel avoids activation");
    req = requestFor(@"wait_for_element");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60000000), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ [req cancel]; });
    double start = NSProcessInfo.processInfo.systemUptime;
    ODResult *r = run(@"wait_for_element", @{@"text": @"missing", @"timeout_ms": @60000, @"interval_ms": @1000}, req, s);
    expect(r.code == ODCodeCancelled && NSProcessInfo.processInfo.systemUptime - start < 0.5, @"cancel interrupts long polling sleep promptly");
    noLease(s, @"cancel finally releases lease"); [s restoreIfIdle];
    b = [MockAXBackend new]; s = sessionFor(b); NSString *error = nil;
    expect([s acquire:&error], @"manual lease acquired"); [s releaseLease]; usleep(15000);
    expect([s acquire:&error], @"new lease acquired before pending idle restore"); usleep(70000);
    expect(b.restores == 0 && b.activations == 1, @"reacquire invalidates earlier idle restore timer");
    [s restoreIfIdle]; expect(b.restores == 0, @"explicit restore preserves active lease");
    [s releaseLease]; usleep(80000); expect(b.restores == 1 && !b.enabled, @"idle timer eventually restores once");
    b = [MockAXBackend new]; b.enabled = YES; s = sessionFor(b);
    expect(run(@"get_ui_elements", @{}, nil, s).isSuccess, @"pre-enabled backend query succeeds"); [s restoreIfIdle];
    expect(b.enabled && b.toggles == 0 && b.restores == 1, @"pre-existing AX enabled state unchanged");
}

int main(void) {
    @autoreleasepool {
        MockAXBackend *b = [MockAXBackend new]; ODAXSession *s = sessionFor(b); NSString *error = nil;
        expect(![s acquire:&error] && error.length, @"main-thread acquire rejected instead of deadlocking");
        expect([s queryForRequest:nil error:&error] == nil, @"main-thread query rejected");
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            testCompactAndMatch(); testNativeTypeClassification(); testListAndPoint(); testTap(); testValidation(); testWait(); testFailuresCancellationAndLeases();
            fprintf(stdout, "AX host tests passed (%lu assertions)\n", (unsigned long)checks); fflush(stdout); exit(0);
        }
    });
    dispatch_main();
}
