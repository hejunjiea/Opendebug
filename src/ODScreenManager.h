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

NS_ASSUME_NONNULL_END
