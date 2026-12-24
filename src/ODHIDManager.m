#import "ODHIDManager.h"

#import "ODIOHIDPrivate.h"
#import "ODScreenManager.h"
#import <UIKit/UIKit.h>

static const uint64_t OD_HID_FALLBACK_SENDER_ID = UINT64_C(0x8000000817319372);
static const NSInteger OD_HID_DIGITIZER_USAGE_PAGE = 0x0D;
static const NSInteger OD_HID_TOUCHSCREEN_USAGE = 0x04;

// IOHID 事件的 SenderID 是发送设备 HID 服务的 IORegistry 注册项 ID；该 ID
// 每次启动会变化，不能把旧设备上的固定 ID 当成当前触摸屏。这里从 IOHID
// 服务中按 Digitizer/TouchScreen 选取本机内置触摸屏并读取其注册项 ID。
// 依据：SimulateTouch 的动态 senderID 采集（IOHIDEventGetSenderID）与
// HID 事件使用 IOHIDEventService 注册项 ID 的公开实现。
static uint64_t ODHIDTouchscreenSenderID(IOHIDEventSystemClientRef client) {
    if (client == NULL) return 0;
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    if (services == NULL) return 0;

    uint64_t firstTouchscreen = 0;
    uint64_t builtInTouchscreen = 0;
    CFIndex count = CFArrayGetCount(services);
    for (CFIndex i = 0; i < count && builtInTouchscreen == 0; i++) {
        IOHIDServiceClientRef service =
            (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        NSNumber *page = CFBridgingRelease(IOHIDServiceClientCopyProperty(
            service, CFSTR("PrimaryUsagePage")));
        NSNumber *usage = CFBridgingRelease(IOHIDServiceClientCopyProperty(
            service, CFSTR("PrimaryUsage")));
        if (![page isKindOfClass:[NSNumber class]] ||
            ![usage isKindOfClass:[NSNumber class]] ||
            page.integerValue != OD_HID_DIGITIZER_USAGE_PAGE ||
            usage.integerValue != OD_HID_TOUCHSCREEN_USAGE) {
            continue;
        }

        CFTypeRef registryIDRef = IOHIDServiceClientGetRegistryID(service);
        uint64_t registryID = 0;
        if (registryIDRef != NULL && CFGetTypeID(registryIDRef) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)registryIDRef,
                             kCFNumberSInt64Type, &registryID);
        }
        if (registryIDRef != NULL) CFRelease(registryIDRef);
        if (registryID == 0) continue;
        if (firstTouchscreen == 0) firstTouchscreen = registryID;

        NSNumber *builtIn = CFBridgingRelease(IOHIDServiceClientCopyProperty(
            service, CFSTR("Built-In")));
        if ([builtIn isKindOfClass:[NSNumber class]] && builtIn.boolValue) {
            builtInTouchscreen = registryID;
        }
    }
    CFRelease(services);
    return builtInTouchscreen ?: firstTouchscreen;
}
static const useconds_t OD_HID_TAP_PHASE_DELAY_US = 50 * 1000;

typedef NS_ENUM(NSInteger, ODHIDTouchPhase) {
    ODHIDTouchPhaseBegan = 0,
    ODHIDTouchPhaseMoved,
    ODHIDTouchPhaseEnded,
};

@interface ODHIDManager ()
@property(nonatomic) IOHIDEventSystemClientRef client;
@property(nonatomic) dispatch_queue_t queue;
@property(nonatomic) CGFloat fixedWidth;
@property(nonatomic) CGFloat fixedHeight;
@property(nonatomic) uint64_t touchscreenSenderID;
@property(nonatomic) uint64_t lastSubmissionSenderID;
@property(nonatomic) BOOL lastSubmissionUsedFallback;
@property(nonatomic) NSTimeInterval lastSubmissionTime;
@property(nonatomic) NSUInteger submissionCount;
@end

@implementation ODHIDManager

+ (instancetype)sharedInstance {
    static ODHIDManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[ODHIDManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.tanyou.opendebug.hid",
                                       DISPATCH_QUEUE_SERIAL);
        _client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        dispatch_block_t readScreen = ^{
            UIScreen *screen = [UIScreen mainScreen];
            self.fixedWidth = screen.fixedCoordinateSpace.bounds.size.width;
            self.fixedHeight = screen.fixedCoordinateSpace.bounds.size.height;
        };
        if ([NSThread isMainThread]) readScreen();
        else dispatch_sync(dispatch_get_main_queue(), readScreen);
    }
    return self;
}

- (BOOL)postEvent:(IOHIDEventRef)event error:(NSString **)error {
    if (self.client == NULL || event == NULL) {
        if (error) *error = @"HID client/event unavailable";
        return NO;
    }
    uint64_t senderID = self.touchscreenSenderID ?: OD_HID_FALLBACK_SENDER_ID;
    self.lastSubmissionSenderID = senderID;
    self.lastSubmissionUsedFallback = (self.touchscreenSenderID == 0);
    self.lastSubmissionTime = [[NSDate date] timeIntervalSince1970];
    self.submissionCount += 1;
    IOHIDEventSetSenderID(event, senderID);
    IOHIDEventSystemClientDispatchEvent(self.client, event);
    return YES;
}

- (double)normalizedX:(CGFloat)x {
    return self.fixedWidth > 0 ? x / self.fixedWidth : 1.0;
}

- (double)normalizedY:(CGFloat)y {
    return self.fixedHeight > 0 ? y / self.fixedHeight : 1.0;
}

- (BOOL)sendTouchAtPoint:(CGPoint)point
                   phase:(ODHIDTouchPhase)phase
                    error:(NSString **)error {
    IOHIDEventRef parent = IOHIDEventCreateDigitizerEvent(
        kCFAllocatorDefault, mach_absolute_time(),
        kIOHIDDigitizerTransducerTypeHand, 99, 1,
        0, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0, 0, 0);
    if (parent == NULL) {
        if (error) *error = @"cannot create parent HID event";
        return NO;
    }

    uint32_t mask = kIOHIDDigitizerEventPosition;
    BOOL range = YES;
    BOOL touch = YES;
    if (phase == ODHIDTouchPhaseBegan) {
        mask = kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch;
    } else if (phase == ODHIDTouchPhaseEnded) {
        mask = kIOHIDDigitizerEventTouch;
        range = NO;
        touch = NO;
    }

    IOHIDEventRef child = IOHIDEventCreateDigitizerFingerEvent(
        kCFAllocatorDefault, mach_absolute_time(), 1, 3, mask,
        [self normalizedX:point.x], [self normalizedY:point.y],
        0.0, 0.0, 0.0, range, touch, 0);
    if (child == NULL) {
        CFRelease(parent);
        if (error) *error = @"cannot create child HID event";
        return NO;
    }
    IOHIDEventSetFloatValue(child, 0xb0014, 0.04);
    IOHIDEventSetFloatValue(child, 0xb0015, 0.04);
    IOHIDEventAppendEvent(parent, child, 0);
    CFRelease(child);

    IOHIDEventSetIntegerValue(parent, 0xb0019, 1);
    IOHIDEventSetIntegerValue(parent, 0x4, 1);
    IOHIDEventSetIntegerValue(parent, 0xb0007, 0x23);
    IOHIDEventSetIntegerValue(parent, 0xb0008, 1);
    IOHIDEventSetIntegerValue(parent, 0xb0009, 1);

    BOOL ok = [self postEvent:parent error:error];
    CFRelease(parent);
    return ok;
}

- (BOOL)performLocked:(BOOL (^)(NSString **error))work
                error:(NSString **)error {
    __block BOOL result = NO;
    __block NSString *localError = nil;
    dispatch_sync(self.queue, ^{
        result = work(&localError);
    });
    if (!result && error) *error = localError ?: @"HID operation failed";
    return result;
}

- (BOOL)screenStateAllowsInjection:(NSString **)error {
    ODScreenSnapshot snapshot = ODScreenSnapshotRead();
    NSString *reason = nil;
    if (!ODScreenSnapshotInteractionAllowed(snapshot, &reason)) {
        if (error) *error = [NSString stringWithFormat:
            @"screen state rejected: %@", reason ?: @"unknown"];
        return NO;
    }
    self.fixedWidth = snapshot.fixedBounds.size.width;
    self.fixedHeight = snapshot.fixedBounds.size.height;
    self.touchscreenSenderID = ODHIDTouchscreenSenderID(self.client);
    return YES;
}

- (BOOL)tapAtPoint:(CGPoint)point error:(NSString **)error {
    return [self performLocked:^BOOL(NSString **localError) {
        if (![self screenStateAllowsInjection:localError]) return NO;
        if (![self sendTouchAtPoint:point phase:ODHIDTouchPhaseBegan error:localError]) return NO;
        usleep(OD_HID_TAP_PHASE_DELAY_US);
        if (![self sendTouchAtPoint:point phase:ODHIDTouchPhaseMoved error:localError]) {
            [self sendTouchAtPoint:point phase:ODHIDTouchPhaseEnded error:NULL];
            return NO;
        }
        usleep(OD_HID_TAP_PHASE_DELAY_US);
        return [self sendTouchAtPoint:point phase:ODHIDTouchPhaseEnded error:localError];
    } error:error];
}

- (BOOL)swipeFromPoint:(CGPoint)from
               toPoint:(CGPoint)to
              duration:(NSTimeInterval)durationMs
                 steps:(NSInteger)steps
                 error:(NSString **)error {
    return [self performLocked:^BOOL(NSString **localError) {
        if (![self screenStateAllowsInjection:localError]) return NO;
        NSTimeInterval duration = durationMs > 0 ? durationMs : 300;
        NSInteger total = steps > 0 ? steps : 20;
        useconds_t delay = (useconds_t)(duration * 1000.0 / total);
        if (![self sendTouchAtPoint:from phase:ODHIDTouchPhaseBegan error:localError]) return NO;
        usleep(delay);
        for (NSInteger i = 1; i <= total; i++) {
            CGFloat t = (CGFloat)i / (CGFloat)total;
            CGPoint point = CGPointMake(from.x + (to.x - from.x) * t,
                                        from.y + (to.y - from.y) * t);
            if (![self sendTouchAtPoint:point phase:ODHIDTouchPhaseMoved error:localError]) {
                [self sendTouchAtPoint:point phase:ODHIDTouchPhaseEnded error:NULL];
                return NO;
            }
            if (i < total) usleep(delay);
        }
        usleep(10 * 1000);
        return [self sendTouchAtPoint:to phase:ODHIDTouchPhaseEnded error:localError];
    } error:error];
}

- (BOOL)longPressAtPoint:(CGPoint)point
                duration:(NSTimeInterval)durationMs
                   error:(NSString **)error {
    NSTimeInterval duration = durationMs > 0 ? durationMs : 500;
    NSInteger steps = MAX(2, (NSInteger)(duration / 50));
    CGPoint held = CGPointMake(point.x + 0.5, point.y + 0.5);
    return [self dragFromPoint:point toPoint:held holdDuration:duration
                 moveDuration:0 steps:steps error:error];
}

- (BOOL)dragFromPoint:(CGPoint)from
              toPoint:(CGPoint)to
         holdDuration:(NSTimeInterval)holdMs
         moveDuration:(NSTimeInterval)moveMs
                steps:(NSInteger)steps
                error:(NSString **)error {
    return [self performLocked:^BOOL(NSString **localError) {
        if (![self screenStateAllowsInjection:localError]) return NO;
        NSTimeInterval hold = holdMs > 0 ? holdMs : 500;
        NSTimeInterval move = moveMs > 0 ? moveMs : 300;
        NSInteger total = MAX((NSInteger)2, steps);
        NSInteger holdSteps = MAX((NSInteger)2, (NSInteger)(hold / 50));
        useconds_t holdDelay = (useconds_t)(hold * 1000.0 / holdSteps);
        if (![self sendTouchAtPoint:from phase:ODHIDTouchPhaseBegan error:localError]) return NO;
        usleep(holdDelay);
        for (NSInteger i = 1; i < holdSteps; i++) {
            if (![self sendTouchAtPoint:from phase:ODHIDTouchPhaseMoved error:localError]) {
                [self sendTouchAtPoint:from phase:ODHIDTouchPhaseEnded error:NULL];
                return NO;
            }
            usleep(holdDelay);
        }
        useconds_t moveDelay = (useconds_t)(MAX(1.0, move) * 1000.0 / total);
        for (NSInteger i = 1; i <= total; i++) {
            CGFloat t = (CGFloat)i / (CGFloat)total;
            CGPoint point = CGPointMake(from.x + (to.x - from.x) * t,
                                        from.y + (to.y - from.y) * t);
            if (![self sendTouchAtPoint:point phase:ODHIDTouchPhaseMoved error:localError]) {
                [self sendTouchAtPoint:point phase:ODHIDTouchPhaseEnded error:NULL];
                return NO;
            }
            if (i < total) usleep(moveDelay);
        }
        usleep(10 * 1000);
        return [self sendTouchAtPoint:to phase:ODHIDTouchPhaseEnded error:localError];
    } error:error];
}

- (NSString *)statusText {
    __block NSString *result = nil;
    dispatch_sync(self.queue, ^{
        uint64_t resolved = ODHIDTouchscreenSenderID(self.client);
        uint64_t activeSender = resolved ?: OD_HID_FALLBACK_SENDER_ID;
        ODScreenSnapshot snapshot = ODScreenSnapshotRead();
        NSString *reason = nil;
        BOOL interactionAllowed = ODScreenSnapshotInteractionAllowed(snapshot, &reason);
        NSString *service = resolved
            ? [NSString stringWithFormat:@"0x%016llx", resolved]
            : @"UNKNOWN";
        NSString *source = resolved ? @"dynamic" : @"fallback";
        NSMutableString *text = [NSMutableString stringWithFormat:
            @"HID 状态（只读自检，不注入）\n"
             "client=%@ touchscreenService=%@ senderID=0x%016llx source=%@\n"
             "fallbackSenderID=0x%016llx fixed=(%.1f,%.1f %.1fx%.1f)\n"
             "interactionAllowed=%@ reason=%@\n",
            self.client != NULL ? @"ready" : @"unavailable",
            service, activeSender, source, OD_HID_FALLBACK_SENDER_ID,
            snapshot.fixedBounds.origin.x, snapshot.fixedBounds.origin.y,
            snapshot.fixedBounds.size.width, snapshot.fixedBounds.size.height,
            interactionAllowed ? @"YES" : @"NO", reason ?: @"none"];
        if (self.submissionCount == 0) {
            [text appendString:@"last=尚未提交过 HID 事件\n"];
        } else {
            [text appendFormat:
                @"last=submitted senderID=0x%016llx source=%@ at=%.3f count=%lu\n",
                self.lastSubmissionSenderID,
                self.lastSubmissionUsedFallback ? @"fallback" : @"dynamic",
                self.lastSubmissionTime,
                (unsigned long)self.submissionCount];
        }
        [text appendString:
            @"说明：submitted 仅表示事件已调用 IOHIDSystem dispatch（该 API 无返回值），"
             "不能证明系统消费了事件或页面已变化；请用 !screen / !shot 前后核对。"];
        result = [text copy];
    });
    return result ?: @"HID 状态不可用";
}

@end
