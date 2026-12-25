#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "ODResult.h"
#import "ODRouter.h"
#import "ODAXSession.h"

NS_ASSUME_NONNULL_BEGIN

/// Captures the current screen as upright PNG pixels plus the fixed screen bounds in points.
/// Returns @{@"png": NSData, @"pixel_width": NSNumber, @"pixel_height": NSNumber,
///           @"fixed_width": NSNumber, @"fixed_height": NSNumber}, or nil with `error`.
typedef NSDictionary<NSString *, id> * _Nullable (^ODOCRCaptureProvider)(NSString * _Nullable * _Nullable error);

/// Sends one framed OCR request to the isolated worker. `cancelled` is polled during I/O.
/// Returns the decoded worker response, or nil with `error` (@"cancelled" when cancelled).
typedef NSDictionary<NSString *, id> * _Nullable (^ODOCRWorkerProvider)(NSDictionary<NSString *, id> *request,
                                                                       NSTimeInterval timeout,
                                                                       BOOL (^cancelled)(void),
                                                                       NSString * _Nullable * _Nullable error);

/// Optional screen-description providers (platform code supplies them; host tests inject fakes).
typedef NSDictionary<NSString *, id> * _Nullable (^ODOCRFrontmostProvider)(void);
typedef NSDictionary<NSString *, id> * _Nullable (^ODOCRScreenshotProvider)(NSString * _Nullable * _Nullable error);

/// Pure-Foundation/CoreGraphics OCR orchestration: validates parameters, captures a frame,
/// forwards exactly one engine request to the worker, maps normalized top-left boxes back to
/// screen points clipped to the requested region, and assembles the result. Never falls back
/// to the other engine on failure. All inference lives in the worker process.
@interface ODOCRService : NSObject

- (instancetype)initWithCaptureProvider:(ODOCRCaptureProvider)captureProvider
                         workerProvider:(ODOCRWorkerProvider)workerProvider NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// ocr_screen. Parameters: engine (vision|paddleocr, default paddleocr), languages (array of
/// strings, Vision only), min_confidence (finite number, clamped to 0..1, default 0.3),
/// region ({x,y,width,height} in screen points; partly off-screen is clipped), fast (bool,
/// default YES; Vision speed preference only).
- (ODResult *)ocrScreenWithParams:(nullable NSDictionary<NSString *, id> *)params
                          request:(nullable ODRequest *)request;

/// describe_screen. Parameters: include_screenshot (bool, default NO), include_ocr (bool,
/// default NO), engine (vision|paddleocr, default paddleocr), clickable_only (bool, default YES).
/// AX and OCR are independent: an OCR failure keeps the AX snapshot and records ocr_error plus
/// explicit degradation markers; a missing screenshot is reported without dropping other data.
- (ODResult *)describeScreenWithParams:(nullable NSDictionary<NSString *, id> *)params
                               request:(nullable ODRequest *)request
                             axSession:(ODAXSession *)axSession
                     frontmostProvider:(nullable ODOCRFrontmostProvider)frontmostProvider
                    screenshotProvider:(nullable ODOCRScreenshotProvider)screenshotProvider;

@end

NS_ASSUME_NONNULL_END
