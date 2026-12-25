// Host-only OCR orchestration tests: pure Foundation, fake capture/worker/AX, no device access.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import "ODOCRService.h"
#import "ODAXTools.h"

static NSUInteger checks;
static void expect(BOOL condition, NSString *message) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}
static NSDictionary *rect(double x, double y, double w, double h) {
    return @{@"x": @(x), @"y": @(y), @"width": @(w), @"height": @(h)};
}
static ODRequest *req(NSString *name) {
    return [[ODRequest alloc] initWithCapability:name params:@{} requestID:NSUUID.UUID.UUIDString entry:ODEntryMCP timeout:10];
}
static NSData *PNG(void) { return [@"PNGDATA" dataUsingEncoding:NSUTF8StringEncoding]; }
static NSDictionary *capture(void) {
    return @{@"png": PNG(), @"pixel_width": @300, @"pixel_height": @600, @"fixed_width": @100, @"fixed_height": @200};
}
static NSDictionary *paddleResponse(NSArray *texts) {
    return @{@"texts": texts, @"worker_pid": @4242, @"provider": @"CPUExecutionProvider"};
}
static NSDictionary *visionResponse(NSArray *texts) {
    return @{@"texts": texts, @"recognition": @{@"engine": @"vision", @"level": @"fast", @"languages": @[@"en-US"], @"uses_cpu_only": @NO}};
}
static NSDictionary *item(NSString *text, double conf, double x, double y, double w, double h) {
    return @{@"text": text, @"confidence": @(conf), @"box": @[@(x), @(y), @(w), @(h)]};
}

@interface MockAXBackend : NSObject <ODAXBackend>
@property(nonatomic, copy) NSArray *nodes;
@property(nonatomic, copy) NSString *failure;
@property(nonatomic) NSUInteger queries;
@property(nonatomic) NSUInteger restores;
@end
@implementation MockAXBackend
- (instancetype)init {
    if ((self = [super init])) {
        _nodes = @[
            @{@"text": @"保存", @"type": @"control", @"frame": rect(10, 20, 30, 40), @"clickable": @YES},
            @{@"text": @"说明文字", @"type": @"element", @"frame": rect(50, 60, 20, 10), @"clickable": @NO},
        ];
    }
    return self;
}
- (BOOL)activate:(NSString **)error { return YES; }
- (NSArray *)elementsWithMaxDepth:(NSUInteger)depth error:(NSString **)error {
    self.queries++;
    if (self.failure) { if (error) *error = self.failure; return nil; }
    return self.nodes;
}
- (void)restore { self.restores++; }
- (NSDictionary *)diagnostics { return @{@"screen_bounds": rect(0, 0, 100, 200)}; }
@end

@implementation ODAXRuntime
+ (instancetype)sharedRuntime { static id instance; static dispatch_once_t once; dispatch_once(&once, ^{ instance = [self new]; }); return instance; }
- (BOOL)activate:(NSString **)error { if (error) *error = @"host runtime stub"; return NO; }
- (NSArray *)elementsWithMaxDepth:(NSUInteger)depth error:(NSString **)error { if (error) *error = @"host runtime stub"; return nil; }
- (void)restore {}
- (NSDictionary *)diagnostics { return @{@"screen_bounds": rect(0, 0, 100, 200)}; }
@end

static ODResult *describeRun(ODOCRService *service, NSDictionary *params, ODRequest *request, ODAXSession *session, ODOCRFrontmostProvider front, ODOCRScreenshotProvider shot) {
    // The real AX backend refuses to query from the main thread; run the service call on a worker queue.
    __block ODResult *result = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        result = [service describeScreenWithParams:params request:request axSession:session frontmostProvider:front screenshotProvider:shot];
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return result;
}

int main(void) { @autoreleasepool {
    __block ODRequest *request = req(@"ocr_screen");
    __block NSInteger captures = 0, workerCalls = 0;
    __block NSDictionary *lastRequest = nil;
    __block NSString *workerError = nil;
    __block NSDictionary *workerResult = nil;
    __block void (^onWorker)(NSDictionary *) = nil;
    __block NSString *captureError = nil;
    __block NSDictionary *captureResult = capture();
    ODOCRCaptureProvider cap = ^NSDictionary *(NSString **error) {
        captures++;
        if (!captureResult) { if (error) *error = captureError; return nil; }
        return captureResult;
    };
    ODOCRWorkerProvider work = ^NSDictionary *(NSDictionary *payload, NSTimeInterval timeout, BOOL (^cancelled)(void), NSString **error) {
        workerCalls++;
        lastRequest = payload;
        if (onWorker) onWorker(payload);
        if (cancelled && cancelled()) { if (error) *error = @"cancelled"; return nil; }
        if (!workerResult) { if (error) *error = workerError ?: @"worker failed"; return nil; }
        return workerResult;
    };
    ODOCRService *service = [[ODOCRService alloc] initWithCaptureProvider:cap workerProvider:work];
    void (^reset)(void) = ^{ captures = 0; workerCalls = 0; lastRequest = nil; workerError = nil; workerResult = nil; onWorker = nil; captureError = nil; captureResult = capture(); request = req(@"ocr_screen"); };

    // --- parameter validation (no capture, no worker) ---
    NSArray<NSDictionary *> *bad = @[
        @{@"engine": @"tesseract"}, @{@"engine": @7},
        @{@"min_confidence": @"0.5"}, @{@"min_confidence": @YES}, @{@"min_confidence": @(NAN)},
        @{@"fast": @1}, @{@"fast": @"yes"},
        @{@"languages": @"en-US"}, @{@"languages": @[@"en-US", @7]}, @{@"languages": @[@""]},
        @{@"region": @"full"}, @{@"region": @{@"x": @0, @"y": @0, @"width": @10}},
        @{@"region": @{@"x": @0, @"y": @0, @"width": @0, @"height": @10}},
        @{@"region": @{@"x": @0, @"y": @0, @"width": @-5, @"height": @10}},
        @{@"region": @{@"x": @NO, @"y": @0, @"width": @10, @"height": @10}},
        @{@"region": @{@"x": @(INFINITY), @"y": @0, @"width": @10, @"height": @10}},
        @{@"region": @{@"x": @(DBL_MAX), @"y": @0, @"width": @(DBL_MAX), @"height": @10}},
    ];
    for (NSDictionary *params in bad) {
        ODResult *r = [service ocrScreenWithParams:params request:request];
        expect(!r.isSuccess && r.code == ODCodeInvalidArgument, [NSString stringWithFormat:@"invalid params rejected: %@ -> %@", params, r.message]);
    }
    expect(captures == 0 && workerCalls == 0, @"invalid params never capture or call worker");
    ODResult *paddleFr = [service ocrScreenWithParams:@{@"engine": @"paddleocr", @"languages": @[@"fr"]} request:request];
    expect(!paddleFr.isSuccess && paddleFr.code == ODCodeInvalidArgument && [paddleFr.message containsString:@"unsupported recognition language"], @"paddleocr rejects unsupported language");
    expect(captures == 0 && workerCalls == 0, @"unsupported language never reaches worker");
    workerResult = paddleResponse(@[]);
    ODResult *nilParams = [service ocrScreenWithParams:nil request:request];
    expect(nilParams.isSuccess && [lastRequest[@"engine"] isEqual:@"paddleocr"], @"nil params uses defaults");
    reset();

    // --- paddleocr default success: mapping, rounding, clipping, filtering ---
    workerResult = paddleResponse(@[
        item(@"登录", 0.987, 0.1, 0.2, 0.3, 0.1),
        item(@"低置信", 0.2, 0.2, 0.2, 0.1, 0.1),
        item(@"左边越界", 0.85, -0.1, 0.1, 0.2, 0.1),
        item(@"零宽", 0.99, 0.1, 0.1, 0.0, 0.1),
        item(@"完全在屏外", 0.99, 1.5, 0.1, 0.2, 0.1),
    ]);
    ODResult *r = [service ocrScreenWithParams:@{} request:request];
    expect(r.isSuccess && r.code == ODCodeOK, [@"paddleocr default success: " stringByAppendingString:r.message]);
    NSDictionary *p = r.payload;
    expect([p[@"recognition"][@"engine"] isEqual:@"paddleocr"] && [p[@"count"] isEqual:@2], [NSString stringWithFormat:@"paddleocr engine + filtered count 2: %@", r.message]);
    NSArray *texts = p[@"texts"];
    expect(texts.count == 2, @"two kept texts");
    NSDictionary *t0 = texts[0], *t1 = texts[1];
    expect([t0[@"text"] isEqual:@"登录"] && fabs([t0[@"confidence"] doubleValue] - 0.99) < 1e-9, @"confidence rounded to 2 decimals");
    expect([t0[@"rect"] isEqual:rect(10, 40, 30, 20)], [NSString stringWithFormat:@"rect mapped to points: %@", t0[@"rect"]]);
    expect([t0[@"tap"] isEqual:@{@"x": @25, @"y": @50}], [NSString stringWithFormat:@"tap center: %@", t0[@"tap"]]);
    expect([t1[@"text"] isEqual:@"左边越界"], @"partially offscreen item kept");
    expect([t1[@"rect"] isEqual:rect(0, 20, 10, 20)] && [t1[@"tap"] isEqual:@{@"x": @5, @"y": @30}], [NSString stringWithFormat:@"offscreen part clipped to screen: %@ %@", t1[@"rect"], t1[@"tap"]]);
    expect([p[@"screen"] isEqual:@{@"width": @100, @"height": @200, @"coordinate_space": @"fixed"}], @"screen info fixed points");
    NSDictionary *rec = p[@"recognition"];
    expect([rec[@"engine"] isEqual:@"paddleocr"] && [rec[@"provider"] isEqual:@"CPUExecutionProvider"] && [rec[@"runtime"] isEqual:@"onnxruntime-1.20.1"] && [rec[@"model"] isEqual:@"PP-OCRv5_mobile"], @"paddleocr recognition identity");
    expect([rec[@"uses_cpu_only"] isEqual:@YES] && [rec[@"level"] isEqual:@"mobile"] && [rec[@"requested_level"] isEqual:@"fast"] && [rec[@"worker_pid"] isEqual:@4242], @"paddleocr recognition level/pid");
    expect([rec[@"languages"] isEqual:@[@"zh-Hans", @"en-US"]] && [rec[@"revision"] isEqual:@5] && [rec[@"confidence_metric"] isEqual:@"mean_ctc_probability"], @"paddleocr languages/revision/metric");
    expect([r.message containsString:@"PaddleOCR 识别到 2 段文字"], @"paddleocr message");
    expect(workerCalls == 1 && captures == 1, @"exactly one capture and one worker call");
    expect([lastRequest[@"engine"] isEqual:@"paddleocr"] && [lastRequest[@"orientation"] isEqual:@1], @"worker request engine/orientation");
    expect([lastRequest[@"image"] isEqual:[PNG() base64EncodedStringWithOptions:0]], @"upright PNG forwarded base64");
    expect([lastRequest[@"roi"] isEqual:@[@0, @0, @1, @1]], @"full-frame normalized roi");
    expect([lastRequest[@"min_confidence"] isEqual:@0.3] && [lastRequest[@"fast"] isEqual:@YES], @"defaults min_confidence 0.3 fast YES");
    expect(lastRequest[@"languages"] == nil, @"paddleocr request omits languages");
    reset();

    // --- region clipping ---
    workerResult = paddleResponse(@[item(@"整幅", 0.95, 0, 0, 1, 1), item(@"区域外", 0.95, 0, 0, 0.1, 0.1)]);
    r = [service ocrScreenWithParams:@{@"region": rect(50, 100, 80, 150)} request:request];
    expect(r.isSuccess && [r.payload[@"count"] isEqual:@1], @"region success with one clipped item");
    expect([lastRequest[@"roi"] isEqual:@[@0.5, @0.5, @0.5, @0.5]], [NSString stringWithFormat:@"clipped normalized roi: %@", lastRequest[@"roi"]]);
    t0 = r.payload[@"texts"][0];
    expect([t0[@"rect"] isEqual:rect(50, 100, 50, 100)] && [t0[@"tap"] isEqual:@{@"x": @75, @"y": @150}], [NSString stringWithFormat:@"item clipped to requested region: %@ %@", t0[@"rect"], t0[@"tap"]]);
    reset();

    // --- wholly offscreen region: explicit empty result, worker never called ---
    r = [service ocrScreenWithParams:@{@"region": rect(200, 0, 10, 10)} request:request];
    expect(r.isSuccess && [r.payload[@"texts"] isEqual:@[]] && [r.payload[@"count"] isEqual:@0], @"offscreen region yields empty success");
    expect(workerCalls == 0 && captures == 1, @"offscreen region does not call worker");
    expect([r.payload[@"recognition"][@"engine"] isEqual:@"paddleocr"] && r.payload[@"recognition"][@"worker_pid"] == nil, @"offscreen paddleocr recognition without invented pid");
    expect([r.payload[@"screen"] isEqual:@{@"width": @100, @"height": @200, @"coordinate_space": @"fixed"}], @"offscreen result carries screen");
    reset();
    r = [service ocrScreenWithParams:@{@"engine": @"vision", @"region": rect(-50, -50, 10, 10), @"fast": @NO} request:request];
    expect(r.isSuccess && [r.payload[@"count"] isEqual:@0] && workerCalls == 0, @"offscreen vision empty without worker");
    expect([r.payload[@"recognition"][@"engine"] isEqual:@"vision"] && [r.payload[@"recognition"][@"level"] isEqual:@"accurate"] && [r.payload[@"recognition"][@"languages"] isEqual:@[@"en-US"]] && [r.payload[@"recognition"][@"uses_cpu_only"] isEqual:@YES], @"offscreen vision recognition metadata");
    expect(r.payload[@"recognition"][@"revision"] == nil && r.payload[@"recognition"][@"worker_pid"] == nil, @"offscreen vision does not invent revision/pid");
    reset();

    // --- cancellation paths ---
    request = req(@"ocr_screen"); [request cancel];
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeCancelled && captures == 0 && workerCalls == 0, @"pre-cancelled never captures or calls worker");
    reset();
    __block ODRequest *cancelTarget = request;
    cancelTarget = request;
    onWorker = ^(NSDictionary *payload) { [cancelTarget cancel]; };
    workerResult = paddleResponse(@[item(@"x", 0.9, 0.1, 0.1, 0.1, 0.1)]);
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeCancelled && workerCalls == 1, @"cancel during worker yields Cancelled even if worker returns data");
    reset();
    cancelTarget = request;
    onWorker = ^(NSDictionary *payload) { [cancelTarget cancel]; };
    workerResult = nil; workerError = @"cancelled";
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeCancelled, @"cancel with worker cancelled error yields Cancelled");
    reset();

    // --- failures never fall back to the other engine ---
    workerResult = nil; workerError = @"boom";
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message isEqual:@"PaddleOCR failed: boom"] && workerCalls == 1, [@"paddleocr failure message: " stringByAppendingString:r.message]);
    reset();
    workerResult = nil; workerError = @"vision unavailable";
    r = [service ocrScreenWithParams:@{@"engine": @"vision"} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message isEqual:@"Vision OCR failed: vision unavailable"] && workerCalls == 1, [@"vision failure message: " stringByAppendingString:r.message]);
    expect([lastRequest[@"engine"] isEqual:@"vision"] && lastRequest[@"languages"] == nil, @"vision failure request uses only vision without languages");
    reset();
    workerResult = @{@"worker_pid": @1};
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message containsString:@"missing texts"], @"missing texts is a failure");
    reset();
    workerResult = @{@"texts": @[], @"recognition": @{@"engine": @"vision"}};
    r = [service ocrScreenWithParams:@{@"engine": @"vision"} request:request];
    expect(r.isSuccess && [r.payload[@"count"] isEqual:@0], @"vision empty texts success");
    reset();
    workerResult = @{@"texts": @[], @"worker_pid": @1};
    r = [service ocrScreenWithParams:@{@"engine": @"vision"} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message containsString:@"missing recognition"], @"vision missing recognition is a failure");
    reset();
    workerResult = @{@"texts": @[@"not a dict"]};
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message containsString:@"malformed text item"], @"non-dict text item rejected");
    reset();
    workerResult = paddleResponse(@[@{@"text": @"x", @"confidence": @YES, @"box": @[@0, @0, @1, @1]}]);
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message containsString:@"malformed text item"], @"boolean confidence rejected");
    reset();
    workerResult = paddleResponse(@[@{@"text": @"x", @"confidence": @0.9, @"box": @[@0, @0, @1]}]);
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && [r.message containsString:@"malformed text item"], @"3-element box rejected");
    reset();
    workerResult = paddleResponse(@[@{@"text": @"x", @"confidence": @0.9, @"box": @[@0, @(NAN), @1, @1]}]);
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && [r.message containsString:@"malformed box"], @"non-finite box rejected");
    reset();
    workerResult = paddleResponse(@[@{@"text": @7, @"confidence": @0.9, @"box": @[@0, @0, @1, @1]}]);
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && [r.message containsString:@"malformed text item"], @"non-string text rejected");
    reset();

    // --- vision success, language/fast forwarding, threshold clamp ---
    workerResult = visionResponse(@[item(@"Hello", 0.9, 0.2, 0.1, 0.3, 0.1)]);
    r = [service ocrScreenWithParams:@{@"engine": @"vision", @"languages": @[@"en-US", @"zh-Hans"], @"fast": @NO, @"min_confidence": @0.8} request:request];
    expect(r.isSuccess && [r.payload[@"count"] isEqual:@1], @"vision success");
    expect([lastRequest[@"languages"] isEqual:@[@"en-US", @"zh-Hans"]] && [lastRequest[@"fast"] isEqual:@NO] && [lastRequest[@"min_confidence"] isEqual:@0.8], @"vision options forwarded");
    expect([r.payload[@"recognition"][@"engine"] isEqual:@"vision"] && [r.payload[@"recognition"][@"level"] isEqual:@"fast"], @"vision recognition echoed from worker");
    expect([r.message containsString:@"Vision 识别到 1 段文字"], @"vision message");
    reset();
    workerResult = visionResponse(@[]);
    r = [service ocrScreenWithParams:@{@"engine": @"vision", @"min_confidence": @5, @"fast": @YES} request:request];
    expect(r.isSuccess && [lastRequest[@"min_confidence"] isEqual:@1.0] && [lastRequest[@"fast"] isEqual:@YES], @"min_confidence clamped to 1.0");
    reset();
    workerResult = visionResponse(@[item(@"low", 0.2, 0.1, 0.1, 0.1, 0.1), item(@"high", 0.8, 0.1, 0.1, 0.1, 0.1)]);
    r = [service ocrScreenWithParams:@{@"engine": @"vision", @"min_confidence": @0.8} request:request];
    expect(r.isSuccess && [r.payload[@"count"] isEqual:@1] && [r.payload[@"texts"][0][@"text"] isEqual:@"high"], @"service also enforces min_confidence on worker output");
    reset();

    // --- capture failures ---
    captureResult = nil; captureError = @"Screen recording permission missing";
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message isEqual:@"Screen recording permission missing"] && workerCalls == 0, @"capture error surfaces without worker call");
    reset();
    captureResult = nil; captureError = nil;
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message containsString:@"Failed to capture"], @"capture nil without error uses generic message");
    reset();
    captureResult = @{@"png": PNG(), @"pixel_width": @300, @"pixel_height": @600, @"fixed_width": @0, @"fixed_height": @200};
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && [r.message containsString:@"invalid pixels or geometry"] && workerCalls == 0, @"zero geometry rejected");
    reset();
    captureResult = @{@"png": [NSData data], @"pixel_width": @300, @"pixel_height": @600, @"fixed_width": @100, @"fixed_height": @200};
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && workerCalls == 0, @"empty png rejected");
    reset();
    captureResult = @{@"png": PNG(), @"pixel_width": @300, @"pixel_height": @600, @"fixed_width": @YES, @"fixed_height": @200};
    r = [service ocrScreenWithParams:@{} request:request];
    expect(!r.isSuccess && r.code == ODCodeFailed && workerCalls == 0, @"boolean geometry rejected");
    reset();

    // ================= describe_screen =================
    MockAXBackend *backend = [MockAXBackend new];
    ODAXSession *session = [[ODAXSession alloc] initWithBackend:backend idleTimeout:0.04];
    ODOCRFrontmostProvider front = ^NSDictionary *{ return @{@"bundleId": @"com.example.app", @"name": @"示例"}; };
    __block NSInteger shots = 0;
    __block NSDictionary *shotResult = nil;
    __block NSString *shotError = nil;
    ODOCRScreenshotProvider shot = ^NSDictionary *(NSString **error) {
        shots++;
        if (!shotResult) { if (error) *error = shotError; return nil; }
        return shotResult;
    };
    void (^resetDescribe)(void) = ^{ reset(); workerResult = nil; workerError = @"worker crashed"; backend.failure = nil; shotResult = nil; shotError = nil; shots = 0; request = req(@"describe_screen"); };

    // default: AX only, clickable_only default YES, no screenshot/ocr keys
    r = describeRun(service, @{}, request, session, front, shot);
    expect(r.isSuccess, [@"describe default success: " stringByAppendingString:r.message]);
    p = r.payload;
    expect([p[@"frontmost"] isEqual:@{@"bundleId": @"com.example.app", @"name": @"示例"}], @"frontmost reported");
    expect([p[@"element_count"] isEqual:@1] && [p[@"elements"] count] == 1, [NSString stringWithFormat:@"clickable_only default keeps one element: %@ err=%@ msg=%@", p[@"elements"], p[@"accessibility_error"], r.message]);
    expect([p[@"elements"][0][@"text"] isEqual:@"保存"] && [p[@"elements"][0][@"clickable"] isEqual:@YES] && [p[@"elements"][0][@"type"] isEqual:@"control"], @"element summary fields");
    expect([p[@"elements"][0][@"rect"] isEqual:rect(10, 20, 30, 40)], [NSString stringWithFormat:@"summary uses visible rect: %@", p[@"elements"][0][@"rect"]]);
    expect(p[@"ocr_texts"] == nil && p[@"screenshot"] == nil && p[@"ocr_error"] == nil && p[@"screenshot_error"] == nil, @"optional layers absent by default");
    expect([p[@"source"] isEqual:@"accessibility"] && [p[@"degraded"] isEqual:@NO] && [p[@"degraded_components"] isEqual:@[]], @"healthy accessibility source not degraded");
    expect([p[@"screen"] isEqual:@{@"width": @100, @"height": @200, @"coordinate_space": @"fixed"}], [NSString stringWithFormat:@"screen from AX: %@", p[@"screen"]]);
    expect(workerCalls == 0 && shots == 0, @"default describe does not run OCR or screenshot");
    resetDescribe();

    // clickable_only NO includes all visible elements; nil frontmost provider omits key
    r = describeRun(service, @{@"clickable_only": @NO}, request, session, nil, nil);
    expect(r.isSuccess && [r.payload[@"element_count"] isEqual:@2], @"clickable_only NO keeps both elements");
    expect(r.payload[@"frontmost"] == nil, @"nil frontmost provider omits frontmost");
    resetDescribe();

    // OCR success combined with AX
    workerResult = paddleResponse(@[item(@"保存", 0.97, 0.1, 0.1, 0.3, 0.2)]);
    r = describeRun(service, @{@"include_ocr": @YES}, request, session, front, shot);
    expect(r.isSuccess && [r.payload[@"source"] isEqual:@"accessibility+ocr"], [NSString stringWithFormat:@"combined source: %@", r.payload[@"source"]]);
    expect([r.payload[@"ocr_texts"] count] == 1 && [r.payload[@"ocr_recognition"][@"engine"] isEqual:@"paddleocr"], @"ocr layer merged");
    expect([r.payload[@"degraded"] isEqual:@NO] && [r.payload[@"degraded_components"] isEqual:@[]] && r.payload[@"ocr_error"] == nil, @"combined healthy not degraded");
    expect([lastRequest[@"engine"] isEqual:@"paddleocr"] && shots == 0, @"describe ocr uses worker and no screenshot");
    resetDescribe();

    // OCR fails: AX snapshot retained, explicit degradation
    r = describeRun(service, @{@"include_ocr": @YES}, request, session, front, shot);
    expect(r.isSuccess, @"describe remains successful when OCR fails");
    p = r.payload;
    expect([p[@"element_count"] isEqual:@1] && [p[@"elements"][0][@"text"] isEqual:@"保存"], @"AX elements survive OCR failure");
    expect([p[@"ocr_error"] isEqual:@"PaddleOCR failed: worker crashed"] && p[@"ocr_texts"] == nil && p[@"ocr_recognition"] == nil, @"ocr error recorded without fake results");
    expect([p[@"degraded"] isEqual:@YES] && [p[@"degraded_components"] isEqual:@[@"ocr"]] && [p[@"source"] isEqual:@"accessibility"], @"OCR degradation explicit");
    expect([r.message containsString:@"降级"] && [r.message containsString:@"ocr"], @"degraded message mentions ocr");
    resetDescribe();

    // AX fails, OCR succeeds: source ocr, accessibility_error, screen from OCR
    backend.failure = @"AX traversal truncated";
    workerResult = paddleResponse(@[item(@"设置", 0.91, 0.2, 0.3, 0.2, 0.1)]);
    r = describeRun(service, @{@"include_ocr": @YES}, request, session, front, shot);
    expect(r.isSuccess, @"describe succeeds when AX fails but OCR works");
    p = r.payload;
    expect([p[@"elements"] isEqual:@[]] && [p[@"element_count"] isEqual:@0] && [p[@"accessibility_error"] isEqual:@"AX traversal truncated"], @"AX failure recorded with empty elements");
    expect([p[@"source"] isEqual:@"ocr"] && [p[@"degraded"] isEqual:@YES] && [p[@"degraded_components"] isEqual:@[@"accessibility"]], @"OCR-only source explicitly degraded for accessibility");
    expect([p[@"ocr_texts"][0][@"text"] isEqual:@"设置"] && [p[@"screen"][@"width"] isEqual:@100], @"OCR texts and screen used when AX unavailable");
    expect(p[@"elements_truncated"] == nil, @"no truncation claim when AX query failed");
    resetDescribe();

    // Screenshot success and failure
    shotResult = @{@"data": @"QUJD", @"mimeType": @"image/jpeg", @"width": @390, @"height": @844};
    r = describeRun(service, @{@"include_screenshot": @YES}, request, session, front, shot);
    p = r.payload;
    expect(r.isSuccess && [p[@"screenshot"] isEqual:@"QUJD"] && [p[@"screenshot_mime"] isEqual:@"image/jpeg"], @"screenshot base64 payload attached");
    expect([p[@"screenshot_width"] isEqual:@390] && [p[@"screenshot_height"] isEqual:@844] && [p[@"screenshot_coordinate_space"] isEqual:@"points"], @"screenshot geometry marked as points");
    expect([p[@"degraded"] isEqual:@NO] && shots == 1 && workerCalls == 0, @"screenshot only does not run OCR");
    resetDescribe();
    shotError = @"no window server";
    r = describeRun(service, @{@"include_screenshot": @YES, @"include_ocr": @YES}, request, session, front, shot);
    p = r.payload;
    expect(r.isSuccess && [p[@"screenshot_error"] isEqual:@"no window server"] && p[@"screenshot"] == nil, @"screenshot failure recorded");
    expect([p[@"degraded_components"] isEqual:@[@"ocr", @"screenshot"]] && [p[@"element_count"] isEqual:@1], @"OCR and screenshot degradation ordered while AX retained");
    resetDescribe();
    shotResult = @{@"data": @"", @"mimeType": @"image/jpeg"};
    r = describeRun(service, @{@"include_screenshot": @YES}, request, session, front, shot);
    expect(r.isSuccess && r.payload[@"screenshot_error"] != nil && [r.payload[@"degraded_components"] isEqual:@[@"screenshot"]], @"empty screenshot data treated as failure");
    resetDescribe();

    // everything fails: still a structured success with source none and all degradations
    backend.failure = @"AX unavailable"; workerError = @"worker missing"; shotError = @"capture denied";
    r = describeRun(service, @{@"include_ocr": @YES, @"include_screenshot": @YES}, request, session, front, shot);
    p = r.payload;
    expect(r.isSuccess && [p[@"source"] isEqual:@"none"] && [p[@"elements"] isEqual:@[]] && [p[@"degraded_components"] isEqual:@[@"accessibility", @"ocr", @"screenshot"]], @"all layers failed yields structured degraded result");
    expect([p[@"frontmost"][@"bundleId"] isEqual:@"com.example.app"], @"frontmost still reported when all layers fail");
    expect([p[@"degraded"] isEqual:@YES] && [r.message containsString:@"accessibility, ocr, screenshot"], @"all-layer degradation summarized");
    resetDescribe();

    // describe parameter validation and cancellation
    for (NSDictionary *params in @[@{@"engine": @"other"}, @{@"include_screenshot": @1}, @{@"include_ocr": @"YES"}, @{@"clickable_only": @0}]) {
        r = describeRun(service, params, request, session, front, shot);
        expect(!r.isSuccess && r.code == ODCodeInvalidArgument, [NSString stringWithFormat:@"describe rejects %@", params]);
    }
    resetDescribe();
    [request cancel];
    r = describeRun(service, @{@"include_ocr": @YES}, request, session, front, shot);
    expect(!r.isSuccess && r.code == ODCodeCancelled && workerCalls == 0 && shots == 0, @"cancelled describe returns Cancelled before work");
    resetDescribe();
    cancelTarget = request;
    onWorker = ^(NSDictionary *payload) { [cancelTarget cancel]; };
    workerResult = paddleResponse(@[item(@"x", 0.9, 0.1, 0.1, 0.1, 0.1)]);
    r = describeRun(service, @{@"include_ocr": @YES, @"include_screenshot": @YES}, request, session, front, shot);
    expect(!r.isSuccess && r.code == ODCodeCancelled && shots == 0, @"cancel during describe OCR aborts before screenshot");
    resetDescribe();

    [session releaseLease];
    printf("OCR service host tests passed (%lu assertions)\n", (unsigned long)checks);
    return 0;
} }
