#import "VisionOCR.h"
#import <Vision/Vision.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <math.h>
#include <unistd.h>

// Vision text recognition inside the isolated OCR worker. The plugin sends an upright PNG
// capture (fixed orientation) and a top-left normalized ROI. This class never touches UIKit
// or screen capture; it only decodes pixels and returns normalized boxes.

static NSArray<NSString *> *VOSupportedLanguages(VNRecognizeTextRequest *request, NSError **error) API_AVAILABLE(ios(13.0)) {
    if (@available(iOS 15.0, *)) {
        return [request supportedRecognitionLanguagesAndReturnError:error];
    }
    return [VNRecognizeTextRequest supportedRecognitionLanguagesForTextRecognitionLevel:request.recognitionLevel
                                                                               revision:request.revision error:error];
}

// Preserve priority order. Accept case/underscore variations and bare language codes such as
// "en", but never silently drop an unsupported language (notably Chinese in the fast path).
static NSArray<NSString *> *VOResolveLanguages(NSArray<NSString *> *languages, NSArray<NSString *> *supported) {
    NSMutableArray *resolved = [NSMutableArray array];
    for (NSString *language in languages) {
        if (![language isKindOfClass:NSString.class]) return nil;
        NSString *tag = [language stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
        NSString *match = nil;
        for (NSString *candidate in supported) {
            if ([tag caseInsensitiveCompare:candidate] == NSOrderedSame) { match = candidate; break; }
        }
        if (!match && tag.length && ![tag containsString:@"-"]) {
            NSString *prefix = [[tag lowercaseString] stringByAppendingString:@"-"];
            for (NSString *candidate in supported) {
                if ([[candidate lowercaseString] hasPrefix:prefix]) { match = candidate; break; }
            }
        }
        if (!match) return nil;
        if (![resolved containsObject:match]) [resolved addObject:match];
    }
    return resolved;
}

static NSString *VOErrorDescription(NSError *error) {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSUInteger depth = 0; error && depth < 4; depth++) {
        [parts addObject:[NSString stringWithFormat:@"%@ (%@:%ld)", error.localizedDescription,
                          error.domain, (long)error.code]];
        error = error.userInfo[NSUnderlyingErrorKey];
    }
    return parts.count ? [parts componentsJoinedByString:@"; "] : @"Vision OCR failed";
}

// Build the BGRA CVPixelBuffer that Vision can consume directly instead of delegating the
// first image conversion to Vision. Cap the longest edge so recognition stays fast. Vision
// reports normalized boxes, so the caller's coordinate mapping is unaffected by downsampling.
// Vision still needs IOSurface/GPU/JPEG IOKit access internally; the worker's signing
// entitlement grants only those specific IOKit client classes.
static CVReturn VOCreateVisionPixelBuffer(CGImageRef src, CGFloat maxEdge,
                                          CVPixelBufferRef *outBuffer) {
    if (!src || !outBuffer) return kCVReturnInvalidArgument;
    *outBuffer = NULL;
    size_t w = CGImageGetWidth(src), h = CGImageGetHeight(src);
    size_t longEdge = MAX(w, h);
    if (longEdge == 0) return kCVReturnInvalidArgument;
    double scale = longEdge > (size_t)maxEdge ? maxEdge / (double)longEdge : 1.0;
    size_t nw = (size_t)llround(w * scale), nh = (size_t)llround(h * scale);
    if (nw == 0 || nh == 0) return kCVReturnInvalidArgument;

    CVPixelBufferRef pixels = NULL;
    CVReturn status = CVPixelBufferCreate(kCFAllocatorDefault, nw, nh,
                                          kCVPixelFormatType_32BGRA, NULL, &pixels);
    if (status != kCVReturnSuccess) return status;
    status = CVPixelBufferLockBaseAddress(pixels, 0);
    if (status != kCVReturnSuccess) {
        CVPixelBufferRelease(pixels);
        return status;
    }
    void *base = CVPixelBufferGetBaseAddress(pixels);
    size_t stride = CVPixelBufferGetBytesPerRow(pixels);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(base, nw, nh, 8, stride, cs,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    BOOL drawn = ctx != NULL;
    if (drawn) {
        CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
        CGContextSetBlendMode(ctx, kCGBlendModeCopy);
        CGContextDrawImage(ctx, CGRectMake(0, 0, nw, nh), src);
        CGContextRelease(ctx);
    }
    CVReturn unlockStatus = CVPixelBufferUnlockBaseAddress(pixels, 0);
    if (!drawn || unlockStatus != kCVReturnSuccess) {
        CVPixelBufferRelease(pixels);
        return unlockStatus != kCVReturnSuccess ? unlockStatus : kCVReturnAllocationFailed;
    }
    *outBuffer = pixels;
    return kCVReturnSuccess;
}

static BOOL VOParseROI(NSArray *roi, CGRect *out) {
    if (![roi isKindOfClass:NSArray.class] || roi.count != 4) return NO;
    double v[4];
    for (int i = 0; i < 4; i++) {
        id n = roi[i];
        if (![n isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)n) == CFBooleanGetTypeID()) return NO;
        v[i] = [n doubleValue];
        if (!isfinite(v[i])) return NO;
    }
    if (v[0] < 0 || v[1] < 0 || v[2] <= 0 || v[3] <= 0) return NO;
    if (v[0] + v[2] > 1.000001 || v[1] + v[3] > 1.000001) return NO;
    *out = CGRectMake(v[0], v[1], MIN(v[2], 1.0 - v[0]), MIN(v[3], 1.0 - v[1]));
    return YES;
}

@implementation VisionOCR

- (NSDictionary *)recognize:(NSDictionary *)request {
    if (![request isKindOfClass:NSDictionary.class]) return @{@"error": @"Vision: invalid request"};
    NSString *encoded = request[@"image"];
    if (![encoded isKindOfClass:NSString.class] || encoded.length == 0) return @{@"error": @"Vision: missing screenshot image"};
    NSData *png = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
    if (!png.length || png.length > 24 * 1024 * 1024) return @{@"error": @"Vision: invalid or oversized screenshot image"};

    CGRect roi = CGRectMake(0, 0, 1, 1);
    if (request[@"roi"] && !VOParseROI(request[@"roi"], &roi)) return @{@"error": @"Vision: invalid region of interest"};

    double minConfidence = 0.3;
    id mc = request[@"min_confidence"];
    if ([mc isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)mc) != CFBooleanGetTypeID()) {
        double value = [mc doubleValue];
        if (isfinite(value)) minConfidence = MAX(0.0, MIN(1.0, value));
    }
    BOOL fast = YES;
    id fastValue = request[@"fast"];
    if ([fastValue isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)fastValue) == CFBooleanGetTypeID()) fast = [fastValue boolValue];

    NSArray *languages = nil;
    id rawLanguages = request[@"languages"];
    if ([rawLanguages isKindOfClass:NSArray.class]) {
        NSMutableArray *kept = [NSMutableArray array];
        for (id item in rawLanguages) if ([item isKindOfClass:NSString.class] && [item length]) [kept addObject:item];
        if (kept.count) languages = kept;
    }

    if (@available(iOS 13.0, *)) {
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)png, NULL);
        if (!source) return @{@"error": @"Vision: screenshot is not a decodable image"};
        CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
        CFRelease(source);
        if (!image) return @{@"error": @"Vision: screenshot is not a decodable image"};
        size_t pw = CGImageGetWidth(image), ph = CGImageGetHeight(image);
        if (pw == 0 || ph == 0 || pw > 8192 || ph > 8192 || (double)pw * (double)ph > 16.0 * 1024 * 1024) {
            CGImageRelease(image);
            return @{@"error": @"Vision: screenshot dimensions are out of range"};
        }

        __block NSArray<VNRecognizedTextObservation *> *observations = nil;
        __block NSError *visionError = nil;
        VNRecognizeTextRequest *req = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *r, NSError *err) {
            visionError = err;
            observations = (NSArray<VNRecognizedTextObservation *> *)r.results;
        }];
        req.recognitionLevel = fast ? VNRequestTextRecognitionLevelFast : VNRequestTextRecognitionLevelAccurate;
        NSArray *requestedLanguages = languages.count ? languages : @[@"en-US"];
        if (!languages.count) {
            if (@available(iOS 14.0, *)) {
                VNRequestTextRecognitionLevel selected = req.recognitionLevel;
                req.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
                NSArray *accurateLanguages = VOSupportedLanguages(req, nil);
                if (VOResolveLanguages(@[@"zh-Hans", @"en-US"], accurateLanguages))
                    requestedLanguages = @[@"zh-Hans", @"en-US"];
                req.recognitionLevel = selected;
            }
        }
        NSMutableArray *adjustments = [NSMutableArray array];
        NSError *languageError = nil;
        NSArray *supported = VOSupportedLanguages(req, &languageError);
        NSArray *resolved = supported ? VOResolveLanguages(requestedLanguages, supported) : nil;
        if (supported && !resolved && fast) {
            // fast is a speed preference, not permission to switch to a Latin-only recognizer.
            req.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
            languageError = nil;
            supported = VOSupportedLanguages(req, &languageError);
            resolved = supported ? VOResolveLanguages(requestedLanguages, supported) : nil;
            [adjustments addObject:@"fast_unsupported_languages"];
        }
        if (!resolved) {
            CGImageRelease(image);
            return @{@"error": languageError ? VOErrorDescription(languageError) :
                [NSString stringWithFormat:@"Vision: languages %@ are not supported by revision %lu on this device. Supported languages: %@",
                 requestedLanguages, (unsigned long)req.revision, supported ?: @[]]};
        }
        req.recognitionLanguages = resolved;
        req.usesLanguageCorrection = req.recognitionLevel == VNRequestTextRecognitionLevelAccurate;
        // Accurate recognition runs on CPU from the first attempt; avoids the failing default
        // compute path seen on some devices without changing language/model support.
        req.usesCPUOnly = req.recognitionLevel == VNRequestTextRecognitionLevelAccurate;
        // Request ROI is top-left normalized; Vision wants bottom-left normalized.
        req.regionOfInterest = CGRectMake(roi.origin.x, 1.0 - roi.origin.y - roi.size.height, roi.size.width, roi.size.height);

        NSDictionary *recognition = @{
            @"engine": @"vision",
            @"requested_level": fast ? @"fast" : @"accurate",
            @"level": req.recognitionLevel == VNRequestTextRecognitionLevelFast ? @"fast" : @"accurate",
            @"languages": req.recognitionLanguages,
            @"revision": @(req.revision),
            @"uses_cpu_only": @(req.usesCPUOnly),
            @"adjustments": adjustments,
            @"worker_pid": @(getpid())
        };

        CVPixelBufferRef pixels = NULL;
        CVReturn pixelStatus = VOCreateVisionPixelBuffer(image, 1600.0, &pixels);
        CGImageRelease(image);
        if (pixelStatus != kCVReturnSuccess || !pixels) {
            return @{@"error": [NSString stringWithFormat:
                @"Vision: unable to allocate BGRA pixel buffer (OSStatus %ld)", (long)pixelStatus]};
        }
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pixels
                                                                                 orientation:kCGImagePropertyOrientationUp options:@{}];
        NSError *performError = nil;
        BOOL ok = [handler performRequests:@[req] error:&performError];
        CVPixelBufferRelease(pixels);
        if (!ok || visionError) return @{@"error": [@"Vision: " stringByAppendingString:VOErrorDescription(performError ?: visionError)]};

        NSMutableArray<NSDictionary *> *texts = [NSMutableArray array];
        for (VNRecognizedTextObservation *obs in observations) {
            VNRecognizedText *top = [[obs topCandidates:1] firstObject];
            if (!top) continue;
            double conf = top.confidence;
            if (conf < minConfidence) continue;
            NSString *str = top.string ?: @"";
            if (str.length == 0) continue;
            // boundingBox is normalized to the ROI (bottom-left). Compose into full-image space.
            CGRect bb = obs.boundingBox;
            double fx = roi.origin.x + bb.origin.x * roi.size.width;
            double fyBottom = (1.0 - roi.origin.y - roi.size.height) + bb.origin.y * roi.size.height;
            double fw = bb.size.width * roi.size.width;
            double fh = bb.size.height * roi.size.height;
            double topNorm = 1.0 - (fyBottom + fh);
            topNorm = MAX(0.0, MIN(1.0, topNorm));
            fx = MAX(0.0, MIN(1.0 - fw, fx));
            [texts addObject:@{
                @"text": str,
                @"confidence": @(round(conf * 100) / 100.0),
                @"box": @[@(fx), @(topNorm), @(fw), @(fh)]
            }];
        }
        return @{@"texts": texts, @"recognition": recognition};
    }
    return @{@"error": @"Vision: requires iOS 13 or later"};
}

@end
