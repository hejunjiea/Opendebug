#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// P0 同步读取一次。坐标空间和锁屏字段必须在主线程同一批采集。
typedef struct {
    CGRect fixedBounds;
    CGRect interfaceBounds;
    CGAffineTransform interfaceToFixed;
    UIInterfaceOrientation orientation;
    BOOL lockedKnown;
    BOOL locked;
    BOOL lockScreenVisibleKnown;
    BOOL lockScreenVisible;
    BOOL stateConflict;
    BOOL screenOnKnown;
    BOOL screenOn;
} ODScreenSnapshot;

FOUNDATION_EXPORT ODScreenSnapshot ODScreenSnapshotRead(void);
FOUNDATION_EXPORT NSString *ODScreenOrientationName(UIInterfaceOrientation orientation);
FOUNDATION_EXPORT BOOL ODScreenSnapshotInteractionAllowed(
    ODScreenSnapshot snapshot,
    NSString * _Nullable * _Nullable reason
);
FOUNDATION_EXPORT NSString * _Nullable ODScreenCaptureJPEGToPath(
    NSString * _Nullable requestedPath,
    NSError * _Nullable * _Nullable error
);
// Point-sized JPEG screenshot as base64 plus point dimensions, for describe_screen.
// Returns @{@"data": NSString, @"mimeType": @"image/jpeg", @"width": NSNumber, @"height": NSNumber}.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ODScreenCaptureJPEGPayload(
    NSError * _Nullable * _Nullable error
);
// Upright, fixed-orientation PNG pixels for OCR plus the fixed screen bounds in points.
// Returns @{@"png": NSData, @"pixel_width": NSNumber, @"pixel_height": NSNumber,
//           @"fixed_width": NSNumber, @"fixed_height": NSNumber}.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ODScreenCaptureForOCR(
    NSError * _Nullable * _Nullable error
);

NS_ASSUME_NONNULL_END
