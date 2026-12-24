#import "ODScreenManager.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

typedef struct __IOSurface *ODScreenIOSurfaceRef;
typedef UIImage * NS_RETURNS_RETAINED (*ODScreenUIImageFunc)(void);
typedef CGImageRef (*ODScreenIOSurfaceImageFunc)(ODScreenIOSurfaceRef surface);

static ODScreenUIImageFunc ODScreenUIImageSymbol(void) {
    static ODScreenUIImageFunc function;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        function = (ODScreenUIImageFunc)dlsym(RTLD_DEFAULT,
                                              "_UICreateScreenUIImage");
    });
    return function;
}

static ODScreenIOSurfaceImageFunc ODScreenIOSurfaceImageSymbol(void) {
    static ODScreenIOSurfaceImageFunc function;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        function = (ODScreenIOSurfaceImageFunc)dlsym(
            RTLD_DEFAULT, "UICreateCGImageFromIOSurface");
    });
    return function;
}

static id ODScreenObject(NSString *className, NSString *selectorName) {
    Class cls = NSClassFromString(className);
    SEL selector = NSSelectorFromString(selectorName);
    if (cls == Nil || selector == NULL || ![cls respondsToSelector:selector]) {
        return nil;
    }
    @try {
        return ((id (*)(id, SEL))objc_msgSend)((id)cls, selector);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL ODScreenReadBool(id target, NSString *selectorName, BOOL *value) {
    SEL selector = NSSelectorFromString(selectorName);
    if (target == nil || selector == NULL || ![target respondsToSelector:selector]) {
        return NO;
    }
    @try {
        BOOL result = ((BOOL (*)(id, SEL))objc_msgSend)(target, selector);
        if (value) *value = result;
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL ODScreenReadInteger(id target, NSString *selectorName, NSInteger *value) {
    SEL selector = NSSelectorFromString(selectorName);
    if (target == nil || selector == NULL || ![target respondsToSelector:selector]) {
        return NO;
    }
    @try {
        NSInteger result = ((NSInteger (*)(id, SEL))objc_msgSend)(target, selector);
        if (value) *value = result;
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static ODScreenSnapshot ODScreenSnapshotReadMainThread(void) {
    ODScreenSnapshot snapshot = {0};
    UIScreen *screen = UIScreen.mainScreen;
    id<UICoordinateSpace> current = screen.coordinateSpace;
    id<UICoordinateSpace> fixed = screen.fixedCoordinateSpace;
    CGPoint origin = [fixed convertPoint:CGPointZero fromCoordinateSpace:current];
    CGPoint x = [fixed convertPoint:CGPointMake(1, 0) fromCoordinateSpace:current];
    CGPoint y = [fixed convertPoint:CGPointMake(0, 1) fromCoordinateSpace:current];
    snapshot.fixedBounds = fixed.bounds;
    snapshot.interfaceBounds = current.bounds;
    snapshot.interfaceToFixed =
        CGAffineTransformMake(x.x - origin.x, x.y - origin.y,
                              y.x - origin.x, y.y - origin.y,
                              origin.x, origin.y);
    snapshot.orientation = UIInterfaceOrientationPortrait;
    if (snapshot.interfaceToFixed.b > 0.5) {
        snapshot.orientation = UIInterfaceOrientationLandscapeLeft;
    } else if (snapshot.interfaceToFixed.b < -0.5) {
        snapshot.orientation = UIInterfaceOrientationLandscapeRight;
    } else if (snapshot.interfaceToFixed.a < -0.5) {
        snapshot.orientation = UIInterfaceOrientationPortraitUpsideDown;
    }

    id springBoard = ODScreenObject(@"SpringBoard", @"sharedApplication");
    id lockScreen = ODScreenObject(@"SBLockScreenManager", @"sharedInstance");
    id lockState = ODScreenObject(@"SBLockStateAggregator", @"sharedInstance");
    id backlight = ODScreenObject(@"SBBacklightController", @"sharedInstance");

    BOOL locked = NO;
    BOOL lockedKnown = NO;
    BOOL lockValueConflict = NO;
    for (NSString *name in @[@"isUILocked", @"isLocked", @"isSecurelyLocked",
                             @"isDeviceLocked"]) {
        BOOL lockManagerValue = NO;
        BOOL springBoardValue = NO;
        BOOL lockManagerRead =
            ODScreenReadBool(lockScreen, name, &lockManagerValue);
        BOOL springBoardRead =
            ODScreenReadBool(springBoard, name, &springBoardValue);
        if (lockManagerRead) {
            locked = locked || lockManagerValue;
            lockedKnown = YES;
        }
        if (springBoardRead) {
            locked = locked || springBoardValue;
            lockedKnown = YES;
        }
        if (lockManagerRead && springBoardRead &&
            lockManagerValue != springBoardValue) {
            lockValueConflict = YES;
        }
    }
    NSInteger rawLockState = 0;
    if (ODScreenReadInteger(lockState, @"lockState", &rawLockState) &&
        !lockedKnown && rawLockState != 0) {
        locked = YES;
        lockedKnown = YES;
    }
    if (!UIApplication.sharedApplication.protectedDataAvailable) {
        locked = YES;
        lockedKnown = YES;
    }
    snapshot.lockedKnown = lockedKnown;
    snapshot.locked = locked;

    BOOL lockScreenVisible = NO;
    BOOL lockScreenVisibleKnown = NO;
    for (NSString *name in @[@"isLockScreenVisible", @"isLockScreenActive",
                             @"isShowingLockScreen", @"lockScreenVisible",
                             @"lockScreenActive"]) {
        BOOL lockManagerValue = NO;
        BOOL springBoardValue = NO;
        BOOL lockManagerRead =
            ODScreenReadBool(lockScreen, name, &lockManagerValue);
        BOOL springBoardRead =
            ODScreenReadBool(springBoard, name, &springBoardValue);
        if (lockManagerRead) {
            lockScreenVisible = lockScreenVisible || lockManagerValue;
            lockScreenVisibleKnown = YES;
        }
        if (springBoardRead) {
            lockScreenVisible = lockScreenVisible || springBoardValue;
            lockScreenVisibleKnown = YES;
        }
        if (lockManagerRead && springBoardRead &&
            lockManagerValue != springBoardValue) {
            lockValueConflict = YES;
        }
    }
    snapshot.lockScreenVisibleKnown = lockScreenVisibleKnown;
    snapshot.lockScreenVisible = lockScreenVisible;
    snapshot.stateConflict = lockValueConflict;

    BOOL screenOn = NO;
    BOOL screenOnKnown = NO;
    BOOL screenOnConflict = NO;
    for (NSString *name in @[@"screenIsOn", @"isScreenOn", @"displayIsOn",
                             @"isDisplayOn", @"isBacklightOn"]) {
        BOOL value = NO;
        if (ODScreenReadBool(backlight, name, &value)) {
            if (screenOnKnown && screenOn != value) {
                screenOnConflict = YES;
            } else if (!screenOnKnown) {
                screenOn = value;
            }
            screenOnKnown = YES;
        }
    }
    if (screenOnConflict) snapshot.stateConflict = YES;
    snapshot.screenOnKnown = screenOnKnown;
    snapshot.screenOn = screenOn;
    return snapshot;
}

ODScreenSnapshot ODScreenSnapshotRead(void) {
    __block ODScreenSnapshot snapshot = {0};
    if (NSThread.isMainThread) {
        snapshot = ODScreenSnapshotReadMainThread();
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            snapshot = ODScreenSnapshotReadMainThread();
        });
    }
    return snapshot;
}

NSString *ODScreenOrientationName(UIInterfaceOrientation orientation) {
    switch (orientation) {
        case UIInterfaceOrientationPortrait: return @"portrait";
        case UIInterfaceOrientationPortraitUpsideDown: return @"portrait_upside_down";
        case UIInterfaceOrientationLandscapeLeft: return @"landscape_left";
        case UIInterfaceOrientationLandscapeRight: return @"landscape_right";
        default: return @"unknown";
    }
}

BOOL ODScreenSnapshotInteractionAllowed(ODScreenSnapshot snapshot,
                                        NSString **reason) {
    if (snapshot.fixedBounds.size.width <= 0 ||
        snapshot.fixedBounds.size.height <= 0) {
        if (reason) *reason = @"fixedCoordinateSpace unavailable";
        return NO;
    }
    if (!snapshot.screenOnKnown || !snapshot.lockedKnown) {
        if (reason) *reason = @"screen/lock state unknown";
        return NO;
    }
    if (!snapshot.lockScreenVisibleKnown) {
        if (reason) *reason = @"lock-screen visibility unknown";
        return NO;
    }
    if (snapshot.stateConflict) {
        if (reason) *reason = @"screen/lock sources conflict";
        return NO;
    }
    if (!snapshot.screenOn || snapshot.locked || snapshot.lockScreenVisible) {
        if (reason) *reason = @"screen off or device locked";
        return NO;
    }
    return YES;
}

static UIImage *ODScreenCaptureImageMainThread(NSString **source) {
    ODScreenUIImageFunc screenImage = ODScreenUIImageSymbol();
    if (screenImage != NULL) {
        UIImage *image = screenImage();
        if (image != nil) {
            if (source) *source = @"_UICreateScreenUIImage";
            return image;
        }
    }

    ODScreenIOSurfaceImageFunc surfaceImage = ODScreenIOSurfaceImageSymbol();
    SEL selector = NSSelectorFromString(@"createScreenIOSurface");
    if (surfaceImage != NULL && [UIWindow respondsToSelector:selector]) {
        ODScreenIOSurfaceRef surface = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        surface = (__bridge ODScreenIOSurfaceRef)[UIWindow performSelector:selector];
#pragma clang diagnostic pop
        if (surface != NULL) {
            CGImageRef cgImage = surfaceImage(surface);
            CFRelease(surface);
            if (cgImage != NULL) {
                UIImage *image = [UIImage imageWithCGImage:cgImage
                                                     scale:UIScreen.mainScreen.scale
                                               orientation:UIImageOrientationUp];
                CGImageRelease(cgImage);
                if (image != nil) {
                    if (source) *source = @"createScreenIOSurface";
                    return image;
                }
            }
        }
    }
    return nil;
}

static UIImage *ODScreenPointSizedImage(UIImage *image,
                                         ODScreenSnapshot snapshot) {
    if (image == nil ||
        snapshot.fixedBounds.size.width < 1.0 ||
        snapshot.fixedBounds.size.height < 1.0) {
        return nil;
    }
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1.0;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:snapshot.fixedBounds.size
                                               format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:(CGRect){CGPointZero, snapshot.fixedBounds.size}];
    }];
}

NSString *ODScreenCaptureJPEGToPath(NSString *requestedPath, NSError **error) {
    __block NSString *savedPath = nil;
    __block NSError *localError = nil;
    dispatch_block_t block = ^{
        ODScreenSnapshot snapshot = ODScreenSnapshotReadMainThread();
        NSString *reason = nil;
        if (!ODScreenSnapshotInteractionAllowed(snapshot, &reason)) {
            localError = [NSError errorWithDomain:@"ODScreenManager"
                                             code:1
                                         userInfo:@{
                NSLocalizedDescriptionKey: reason ?: @"screen state unavailable"
            }];
            return;
        }
        NSString *source = nil;
        UIImage *captured = ODScreenCaptureImageMainThread(&source);
        UIImage *pointSized = ODScreenPointSizedImage(captured, snapshot);
        if (pointSized == nil) {
            localError = [NSError errorWithDomain:@"ODScreenManager"
                                             code:2
                                         userInfo:@{
                NSLocalizedDescriptionKey:@"screenshot capture failed"
            }];
            return;
        }
        NSData *jpeg = UIImageJPEGRepresentation(pointSized, 0.82);
        if (jpeg.length == 0) {
            localError = [NSError errorWithDomain:@"ODScreenManager"
                                             code:3
                                         userInfo:@{
                NSLocalizedDescriptionKey:@"JPEG encoding failed"
            }];
            return;
        }

        NSString *path = requestedPath.length
            ? requestedPath
            : @"/tmp/ODebugShot.jpg";
        if (!path.isAbsolutePath) {
            localError = [NSError errorWithDomain:@"ODScreenManager"
                                             code:4
                                         userInfo:@{
                NSLocalizedDescriptionKey:@"screenshot path must be absolute"
            }];
            return;
        }
        NSString *directory = path.stringByDeletingLastPathComponent;
        NSError *directoryError = nil;
        if (![[NSFileManager defaultManager]
                createDirectoryAtPath:directory
          withIntermediateDirectories:YES
                           attributes:nil
                                error:&directoryError]) {
            localError = [NSError errorWithDomain:@"ODScreenManager"
                                             code:5
                                         userInfo:@{
                NSLocalizedDescriptionKey: @"screenshot directory creation failed",
                NSUnderlyingErrorKey: directoryError ?: [NSNull null]
            }];
            return;
        }
        if (![jpeg writeToFile:path atomically:YES]) {
            localError = [NSError errorWithDomain:@"ODScreenManager"
                                             code:6
                                         userInfo:@{
                NSLocalizedDescriptionKey:@"screenshot write failed"
            }];
            return;
        }
        savedPath = path;
    };
    if (NSThread.isMainThread) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
    if (localError != nil && error != NULL) *error = localError;
    return savedPath;
}
