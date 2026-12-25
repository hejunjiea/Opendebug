#import "ODOCRService.h"
#import "ODAXTools.h"
#import "ODResult.h"
#import <math.h>

static const NSTimeInterval kODOCRWorkerTimeout = 30.0;

static BOOL ODOCRIsNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}

static BOOL ODOCRIsBool(id value) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

typedef struct {
    NSString *engine;
    double minConfidence;
    NSArray<NSString *> *languages;
    BOOL fast;
    BOOL hasRegion;
    CGRect region;
} ODOCROptions;

static BOOL ODOCRParseRegion(id region, CGRect *out, NSString **error) {
    if (![region isKindOfClass:NSDictionary.class]) {
        *error = @"Invalid region: expected an object with x, y, width and height";
        return NO;
    }
    NSArray<NSString *> *keys = @[@"x", @"y", @"width", @"height"];
    double values[4];
    for (NSUInteger i = 0; i < keys.count; i++) {
        id value = region[keys[i]];
        if (!ODOCRIsNumber(value) || !isfinite([value doubleValue])) {
            *error = [NSString stringWithFormat:@"Invalid region.%@: expected a finite number", keys[i]];
            return NO;
        }
        values[i] = [value doubleValue];
    }
    if (values[2] <= 0 || values[3] <= 0) {
        *error = @"Invalid region: width and height must be greater than 0";
        return NO;
    }
    if (!isfinite(values[0] + values[2]) || !isfinite(values[1] + values[3])) {
        *error = @"Invalid region: x + width and y + height must be finite";
        return NO;
    }
    *out = CGRectMake(values[0], values[1], values[2], values[3]);
    return YES;
}

static BOOL ODOCRParseOptions(NSDictionary *params, BOOL full, ODOCROptions *opt, NSString **error) {
    id engine = params[@"engine"];
    if (!engine) engine = @"paddleocr";
    if (![engine isKindOfClass:NSString.class] || (![engine isEqualToString:@"vision"] && ![engine isEqualToString:@"paddleocr"])) {
        *error = @"Invalid engine: expected 'vision' or 'paddleocr'";
        return NO;
    }
    opt->engine = engine;
    opt->minConfidence = 0.3;
    opt->languages = nil;
    opt->fast = YES;
    opt->hasRegion = NO;
    opt->region = CGRectZero;
    if (!full) return YES;

    id mc = params[@"min_confidence"];
    if (mc) {
        if (!ODOCRIsNumber(mc) || !isfinite([mc doubleValue])) {
            *error = @"Invalid min_confidence: expected a finite number in 0..1";
            return NO;
        }
        opt->minConfidence = MAX(0.0, MIN(1.0, [mc doubleValue]));
    }
    id langs = params[@"languages"];
    if (langs && ![langs isKindOfClass:NSArray.class]) {
        *error = @"Invalid languages: expected an array of strings";
        return NO;
    }
    if ([langs isKindOfClass:NSArray.class]) {
        NSMutableArray<NSString *> *kept = [NSMutableArray array];
        for (id item in langs) {
            if (![item isKindOfClass:NSString.class] || ![item length]) {
                *error = @"Invalid languages: expected nonempty strings";
                return NO;
            }
            [kept addObject:item];
        }
        if (kept.count) opt->languages = kept;
    }
    id fast = params[@"fast"];
    if (fast) {
        if (!ODOCRIsBool(fast)) {
            *error = @"Invalid fast: expected a boolean";
            return NO;
        }
        opt->fast = [fast boolValue];
    }
    id region = params[@"region"];
    if (region) {
        if (!ODOCRParseRegion(region, &opt->region, error)) return NO;
        opt->hasRegion = YES;
    }
    if ([opt->engine isEqualToString:@"paddleocr"] && opt->languages.count) {
        NSArray<NSString *> *allowed = @[@"zh", @"zh-hans", @"zh-hant", @"zh-cn", @"zh-tw", @"en", @"en-us", @"en-gb"];
        for (NSString *language in opt->languages) {
            NSString *tag = [[language stringByReplacingOccurrencesOfString:@"_" withString:@"-"] lowercaseString];
            if (![allowed containsObject:tag]) {
                *error = [NSString stringWithFormat:@"PaddleOCR: unsupported recognition language %@ (model supports Chinese and English)", language];
                return NO;
            }
        }
    }
    return YES;
}

static NSDictionary<NSString *, id> *ODOCRScreenInfo(double width, double height) {
    return @{@"width": @((int)lround(width)), @"height": @((int)lround(height)), @"coordinate_space": @"fixed"};
}

static NSMutableDictionary<NSString *, id> *ODOCRPaddleRecognition(BOOL fast) {
    return [@{
        @"engine": @"paddleocr",
        @"provider": @"CPUExecutionProvider",
        @"runtime": @"onnxruntime-1.20.1",
        @"model": @"PP-OCRv5_mobile",
        @"uses_cpu_only": @YES,
        @"requested_level": fast ? @"fast" : @"accurate",
        @"level": @"mobile",
        @"languages": @[@"zh-Hans", @"en-US"],
        @"revision": @5,
        @"adjustments": @[@"fixed_mobile_model"],
        @"confidence_metric": @"mean_ctc_probability",
    } mutableCopy];
}

static NSDictionary<NSString *, id> *ODOCRVisionEmptyRecognition(ODOCROptions opt) {
    // Only used when the requested region lies wholly off-screen: the engine is never asked
    // to recognize anything, so no revision/worker fields are invented here.
    return @{
        @"engine": @"vision",
        @"requested_level": opt.fast ? @"fast" : @"accurate",
        @"level": opt.fast ? @"fast" : @"accurate",
        @"languages": opt.languages.count ? opt.languages : @[@"en-US"],
        @"uses_cpu_only": @(!opt.fast),
        @"adjustments": @[],
    };
}

@implementation ODOCRService {
    ODOCRCaptureProvider _captureProvider;
    ODOCRWorkerProvider _workerProvider;
}

- (instancetype)initWithCaptureProvider:(ODOCRCaptureProvider)captureProvider
                         workerProvider:(ODOCRWorkerProvider)workerProvider {
    self = [super init];
    if (self) {
        _captureProvider = [captureProvider copy];
        _workerProvider = [workerProvider copy];
    }
    return self;
}

/// Shared implementation for ocr_screen and the OCR layer of describe_screen.
- (ODResult *)recognizeWithOptions:(ODOCROptions)opt request:(ODRequest *)request {
    if (request.isCancelled) return [ODResult error:ODCodeCancelled message:@"OCR request cancelled"];

    NSString *capError = nil;
    NSDictionary *capture = _captureProvider ? _captureProvider(&capError) : nil;
    if (![capture isKindOfClass:NSDictionary.class]) {
        return [ODResult error:ODCodeFailed message:capError.length ? capError : @"Failed to capture screen for OCR"];
    }
    NSData *png = [capture[@"png"] isKindOfClass:NSData.class] ? capture[@"png"] : nil;
    id pw = capture[@"pixel_width"], ph = capture[@"pixel_height"];
    id fw = capture[@"fixed_width"], fh = capture[@"fixed_height"];
    if (!png.length || !ODOCRIsNumber(pw) || !ODOCRIsNumber(ph) || !ODOCRIsNumber(fw) || !ODOCRIsNumber(fh)) {
        return [ODResult error:ODCodeFailed message:@"Screen capture returned invalid pixels or geometry"];
    }
    double pixelW = [pw doubleValue], pixelH = [ph doubleValue];
    double W = [fw doubleValue], H = [fh doubleValue];
    if (!(pixelW > 0) || !(pixelH > 0) || !(W > 0) || !(H > 0) || !isfinite(W) || !isfinite(H)) {
        return [ODResult error:ODCodeFailed message:@"Screen capture returned invalid pixels or geometry"];
    }
    NSDictionary *screen = ODOCRScreenInfo(W, H);
    CGRect bounds = CGRectMake(0, 0, W, H);
    CGRect fixedRegion = bounds;
    if (opt.hasRegion) fixedRegion = CGRectIntersection(bounds, opt.region);
    if (opt.hasRegion && (CGRectIsNull(fixedRegion) || CGRectIsEmpty(fixedRegion))) {
        // Wholly off-screen: never run an engine on the wrong region; return an explicit empty set.
        NSDictionary *recognition = [opt.engine isEqualToString:@"paddleocr"]
            ? ODOCRPaddleRecognition(opt.fast) : ODOCRVisionEmptyRecognition(opt);
        return [ODResult okWithPayload:@{@"texts": @[], @"count": @0, @"recognition": recognition, @"screen": screen}
                               message:@"OCR 区域在屏幕外，未识别到文字"];
    }
    if (request.isCancelled) return [ODResult error:ODCodeCancelled message:@"OCR request cancelled"];

    // Normalize the clipped fixed-orientation region to the upright PNG (top-left origin).
    double rx = MAX(0.0, MIN(1.0, (CGRectGetMinX(fixedRegion) - CGRectGetMinX(bounds)) / W));
    double ry = MAX(0.0, MIN(1.0, (CGRectGetMinY(fixedRegion) - CGRectGetMinY(bounds)) / H));
    double rw = MAX(0.0, MIN(1.0 - rx, CGRectGetWidth(fixedRegion) / W));
    double rh = MAX(0.0, MIN(1.0 - ry, CGRectGetHeight(fixedRegion) / H));
    if (!(rw > 0) || !(rh > 0)) {
        NSDictionary *recognition = [opt.engine isEqualToString:@"paddleocr"]
            ? ODOCRPaddleRecognition(opt.fast) : ODOCRVisionEmptyRecognition(opt);
        return [ODResult okWithPayload:@{@"texts": @[], @"count": @0, @"recognition": recognition, @"screen": screen}
                               message:@"OCR 区域在屏幕外，未识别到文字"];
    }

    NSMutableDictionary<NSString *, id> *payload = [@{
        @"engine": opt.engine,
        @"image": [png base64EncodedStringWithOptions:0],
        @"orientation": @1,
        @"roi": @[@(rx), @(ry), @(rw), @(rh)],
        @"min_confidence": @(opt.minConfidence),
        @"fast": @(opt.fast),
    } mutableCopy];
    if ([opt.engine isEqualToString:@"vision"] && opt.languages.count) payload[@"languages"] = opt.languages;

    NSString *workerError = nil;
    __block BOOL pollCancelled = NO;
    NSDictionary *response = _workerProvider ? _workerProvider(payload, kODOCRWorkerTimeout, ^BOOL{
        pollCancelled = request.isCancelled;
        return pollCancelled;
    }, &workerError) : nil;
    if (request.isCancelled || pollCancelled) return [ODResult error:ODCodeCancelled message:@"OCR request cancelled"];
    if (![response isKindOfClass:NSDictionary.class]) {
        NSString *reason = workerError.length ? workerError : @"OCR worker failed";
        return [ODResult error:ODCodeFailed message:([opt.engine isEqualToString:@"vision"] ? [@"Vision OCR failed: " stringByAppendingString:reason]
                                                                                         : [@"PaddleOCR failed: " stringByAppendingString:reason])];
    }
    id textsObj = response[@"texts"];
    if (![textsObj isKindOfClass:NSArray.class]) {
        return [ODResult error:ODCodeFailed message:@"OCR worker returned an invalid result (missing texts)"];
    }
    NSMutableDictionary<NSString *, id> *recognition = nil;
    if ([opt.engine isEqualToString:@"paddleocr"]) {
        recognition = ODOCRPaddleRecognition(opt.fast);
        id pid = response[@"worker_pid"];
        if (ODOCRIsNumber(pid)) recognition[@"worker_pid"] = pid;
    } else {
        id rec = response[@"recognition"];
        if (![rec isKindOfClass:NSDictionary.class]) {
            return [ODResult error:ODCodeFailed message:@"Vision OCR worker returned an invalid result (missing recognition)"];
        }
        recognition = [rec mutableCopy];
    }

    NSMutableArray<NSDictionary *> *texts = [NSMutableArray array];
    for (id item in textsObj) {
        if (![item isKindOfClass:NSDictionary.class]) return [ODResult error:ODCodeFailed message:@"OCR worker returned a malformed text item"];
        id text = item[@"text"], confidence = item[@"confidence"], box = item[@"box"];
        if (![text isKindOfClass:NSString.class] || !ODOCRIsNumber(confidence) || !isfinite([confidence doubleValue]) ||
            ![box isKindOfClass:NSArray.class] || [box count] != 4) {
            return [ODResult error:ODCodeFailed message:@"OCR worker returned a malformed text item"];
        }
        double b[4];
        for (int i = 0; i < 4; i++) {
            if (!ODOCRIsNumber(box[i]) || !isfinite([box[i] doubleValue])) {
                return [ODResult error:ODCodeFailed message:@"OCR worker returned a malformed box"];
            }
            b[i] = [box[i] doubleValue];
        }
        if (b[2] <= 0 || b[3] <= 0) continue;
        // Worker boxes are upright-image normalized top-left; map to fixed screen points and
        // clip to the requested region so off-screen or oversized boxes never leak outside it.
        CGRect rect = CGRectMake(b[0] * W, b[1] * H, b[2] * W, b[3] * H);
        rect = CGRectIntersection(rect, fixedRegion);
        if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) continue;
        int x = (int)lround(rect.origin.x), y = (int)lround(rect.origin.y);
        int w = (int)lround(rect.size.width), h = (int)lround(rect.size.height);
        double rawConfidence = MAX(0.0, MIN(1.0, [confidence doubleValue]));
        if (rawConfidence + 1e-9 < opt.minConfidence) continue;
        double conf = round(rawConfidence * 100.0) / 100.0;
        [texts addObject:@{
            @"text": text,
            @"confidence": @(conf),
            @"rect": @{@"x": @(x), @"y": @(y), @"width": @(w), @"height": @(h)},
            @"tap": @{@"x": @(x + w / 2), @"y": @(y + h / 2)},
        }];
    }
    return [ODResult okWithPayload:@{@"texts": texts, @"count": @(texts.count), @"recognition": recognition, @"screen": screen}
                           message:[NSString stringWithFormat:@"%@ 识别到 %lu 段文字",
                                    [opt.engine isEqualToString:@"vision"] ? @"Vision" : @"PaddleOCR", (unsigned long)texts.count]];
}

- (ODResult *)ocrScreenWithParams:(NSDictionary<NSString *, id> *)params request:(ODRequest *)request {
    NSDictionary *p = [params isKindOfClass:NSDictionary.class] ? params : @{};
    ODOCROptions opt;
    NSString *error = nil;
    if (!ODOCRParseOptions(p, YES, &opt, &error)) return [ODResult error:ODCodeInvalidArgument message:error];
    return [self recognizeWithOptions:opt request:request];
}

static NSDictionary *ODOCRElementSummary(NSDictionary *element) {
    NSMutableDictionary *summary = [NSMutableDictionary dictionary];
    if ([element[@"text"] isKindOfClass:NSString.class]) summary[@"text"] = element[@"text"];
    if ([element[@"type"] isKindOfClass:NSString.class]) summary[@"type"] = element[@"type"];
    if (element[@"clickable"]) summary[@"clickable"] = element[@"clickable"];
    NSDictionary *rect = [element[@"visible_rect"] isKindOfClass:NSDictionary.class] ? element[@"visible_rect"]
                       : ([element[@"rect"] isKindOfClass:NSDictionary.class] ? element[@"rect"] : nil);
    if (rect) summary[@"rect"] = rect;
    return summary;
}

- (ODResult *)describeScreenWithParams:(NSDictionary<NSString *, id> *)params
                               request:(ODRequest *)request
                             axSession:(ODAXSession *)axSession
                     frontmostProvider:(ODOCRFrontmostProvider)frontmostProvider
                    screenshotProvider:(ODOCRScreenshotProvider)screenshotProvider {
    NSDictionary *p = [params isKindOfClass:NSDictionary.class] ? params : @{};
    ODOCROptions opt;
    NSString *error = nil;
    if (!ODOCRParseOptions(p, NO, &opt, &error)) return [ODResult error:ODCodeInvalidArgument message:error];
    BOOL includeScreenshot = NO, includeOCR = NO, clickableOnly = YES;
    for (NSString *key in @[@"include_screenshot", @"include_ocr", @"clickable_only"]) {
        id value = p[key];
        if (value && !ODOCRIsBool(value)) {
            return [ODResult error:ODCodeInvalidArgument message:[key stringByAppendingString:@" must be a boolean"]];
        }
    }
    if (p[@"include_screenshot"]) includeScreenshot = [p[@"include_screenshot"] boolValue];
    if (p[@"include_ocr"]) includeOCR = [p[@"include_ocr"] boolValue];
    if (p[@"clickable_only"]) clickableOnly = [p[@"clickable_only"] boolValue];
    if (request.isCancelled) return [ODResult error:ODCodeCancelled message:@"describe_screen cancelled"];

    NSMutableDictionary<NSString *, id> *out = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *degradedComponents = [NSMutableArray array];

    // Frontmost application (best effort; omitted when unavailable).
    NSDictionary *frontmost = frontmostProvider ? frontmostProvider() : nil;
    if ([frontmost isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *fm = [NSMutableDictionary dictionary];
        if ([frontmost[@"bundleId"] isKindOfClass:NSString.class]) fm[@"bundleId"] = frontmost[@"bundleId"];
        if ([frontmost[@"name"] isKindOfClass:NSString.class]) fm[@"name"] = frontmost[@"name"];
        if (fm.count) out[@"frontmost"] = fm;
    }

    // Accessibility tree via the existing AX capability (lease/idle restore handled there).
    NSDictionary *axParams = @{@"clickable_only": @(clickableOnly), @"visible_only": @YES, @"max_elements": @2000};
    ODResult *axResult = ODAXExecuteTool(@"get_ui_elements", axParams, request, axSession, nil);
    BOOL axOK = axResult.isSuccess && [axResult.payload[@"elements"] isKindOfClass:NSArray.class];
    NSMutableArray<NSDictionary *> *outElements = [NSMutableArray array];
    if (axOK) {
        for (id element in axResult.payload[@"elements"]) {
            if ([element isKindOfClass:NSDictionary.class]) [outElements addObject:ODOCRElementSummary(element)];
        }
        if ([axResult.payload[@"truncated"] boolValue]) out[@"elements_truncated"] = @YES;
        if ([axResult.payload[@"screen"] isKindOfClass:NSDictionary.class]) out[@"screen"] = axResult.payload[@"screen"];
        if (!out[@"screen"] && axSession) {
            // The AX list payload carries no screen rect; use the session's runtime bounds instead.
            NSDictionary *runtime = [axSession diagnostics][@"runtime"];
            NSDictionary *bounds = [runtime isKindOfClass:NSDictionary.class] ? runtime[@"screen_bounds"] : nil;
            if ([bounds isKindOfClass:NSDictionary.class]) {
                double width = [bounds[@"width"] doubleValue], height = [bounds[@"height"] doubleValue];
                if (width > 0 && height > 0 && isfinite(width) && isfinite(height)) out[@"screen"] = ODOCRScreenInfo(width, height);
            }
        }
    } else {
        out[@"accessibility_error"] = axResult.message.length ? axResult.message : @"Accessibility query failed";
        [degradedComponents addObject:@"accessibility"];
    }
    out[@"elements"] = outElements;
    out[@"element_count"] = @(outElements.count);
    NSString *source = axOK ? @"accessibility" : @"";

    // Optional OCR layer through the same isolated worker and no cross-engine fallback.
    if (includeOCR) {
        if (request.isCancelled) return [ODResult error:ODCodeCancelled message:@"describe_screen cancelled"];
        ODResult *ocrResult = [self recognizeWithOptions:opt request:request];
        if (request.isCancelled) return [ODResult error:ODCodeCancelled message:@"describe_screen cancelled"];
        NSDictionary *ocr = ocrResult.payload;
        if (ocrResult.isSuccess && [ocr[@"texts"] isKindOfClass:NSArray.class]) {
            out[@"ocr_texts"] = ocr[@"texts"];
            out[@"ocr_recognition"] = ocr[@"recognition"] ?: @{};
            source = source.length ? [source stringByAppendingString:@"+ocr"] : @"ocr";
            if (!out[@"screen"] && [ocr[@"screen"] isKindOfClass:NSDictionary.class]) out[@"screen"] = ocr[@"screen"];
        } else {
            out[@"ocr_error"] = ocrResult.message.length ? ocrResult.message : @"OCR failed";
            [degradedComponents addObject:@"ocr"];
        }
    }

    // Optional point-sized JPEG screenshot.
    if (includeScreenshot) {
        if (request.isCancelled) return [ODResult error:ODCodeCancelled message:@"describe_screen cancelled"];
        NSString *shotError = nil;
        NSDictionary *shot = screenshotProvider ? screenshotProvider(&shotError) : nil;
        if ([shot isKindOfClass:NSDictionary.class] && [shot[@"data"] isKindOfClass:NSString.class] && [shot[@"data"] length]) {
            out[@"screenshot"] = shot[@"data"];
            out[@"screenshot_mime"] = [shot[@"mimeType"] isKindOfClass:NSString.class] ? shot[@"mimeType"] : @"image/jpeg";
            if (ODOCRIsNumber(shot[@"width"])) out[@"screenshot_width"] = shot[@"width"];
            if (ODOCRIsNumber(shot[@"height"])) out[@"screenshot_height"] = shot[@"height"];
            out[@"screenshot_coordinate_space"] = @"points";
        } else {
            out[@"screenshot_error"] = shotError.length ? shotError : @"Screenshot capture failed";
            [degradedComponents addObject:@"screenshot"];
        }
    }

    out[@"source"] = source.length ? source : @"none";
    out[@"degraded"] = @(degradedComponents.count > 0);
    out[@"degraded_components"] = degradedComponents;
    NSString *message = degradedComponents.count
        ? [NSString stringWithFormat:@"屏幕描述已降级：%@ 不可用", [degradedComponents componentsJoinedByString:@", "]]
        : [NSString stringWithFormat:@"屏幕描述完成（来源：%@，%lu 个元素）", out[@"source"], (unsigned long)outElements.count];
    return [ODResult okWithPayload:out message:message];
}

@end
