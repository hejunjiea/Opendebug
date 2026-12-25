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

static NSInteger ODHIDKeyboardUsageForCharacter(unichar character, BOOL *needsShift) {
    *needsShift = NO;
    if (character >= 'a' && character <= 'z') return 0x04 + (character - 'a');
    if (character >= 'A' && character <= 'Z') {
        *needsShift = YES;
        return 0x04 + (character - 'A');
    }
    if (character >= '1' && character <= '9') return 0x1E + (character - '1');
    switch (character) {
        case '0': return 0x27; case ' ': return 0x2C; case '\n': return 0x28;
        case '\t': return 0x2B; case '-': return 0x2D; case '=': return 0x2E;
        case '[': return 0x2F; case ']': return 0x30; case '\\': return 0x31;
        case ';': return 0x33; case '\'': return 0x34; case '`': return 0x35;
        case ',': return 0x36; case '.': return 0x37; case '/': return 0x38;
        case '!': *needsShift = YES; return 0x1E; case '@': *needsShift = YES; return 0x1F;
        case '#': *needsShift = YES; return 0x20; case '$': *needsShift = YES; return 0x21;
        case '%': *needsShift = YES; return 0x22; case '^': *needsShift = YES; return 0x23;
        case '&': *needsShift = YES; return 0x24; case '*': *needsShift = YES; return 0x25;
        case '(': *needsShift = YES; return 0x26; case ')': *needsShift = YES; return 0x27;
        case '_': *needsShift = YES; return 0x2D; case '+': *needsShift = YES; return 0x2E;
        case '{': *needsShift = YES; return 0x2F; case '}': *needsShift = YES; return 0x30;
        case '|': *needsShift = YES; return 0x31; case ':': *needsShift = YES; return 0x33;
        case '"': *needsShift = YES; return 0x34; case '~': *needsShift = YES; return 0x35;
        case '<': *needsShift = YES; return 0x36; case '>': *needsShift = YES; return 0x37;
        case '?': *needsShift = YES; return 0x38;
        default: return 0;
    }
}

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

- (BOOL)sendTapAtPointLocked:(CGPoint)point error:(NSString **)error {
    if (![self sendTouchAtPoint:point phase:ODHIDTouchPhaseBegan error:error]) return NO;
    usleep(OD_HID_TAP_PHASE_DELAY_US);
    if (![self sendTouchAtPoint:point phase:ODHIDTouchPhaseMoved error:error]) {
        [self sendTouchAtPoint:point phase:ODHIDTouchPhaseEnded error:NULL];
        return NO;
    }
    usleep(OD_HID_TAP_PHASE_DELAY_US);
    return [self sendTouchAtPoint:point phase:ODHIDTouchPhaseEnded error:error];
}

- (BOOL)doubleTapAtPoint:(CGPoint)point
              intervalMs:(NSTimeInterval)intervalMs
                   error:(NSString **)error {
    return [self performLocked:^BOOL(NSString **localError) {
        if (![self screenStateAllowsInjection:localError]) return NO;
        if (![self sendTapAtPointLocked:point error:localError]) return NO;
        NSTimeInterval wait = intervalMs > 0 ? intervalMs : 100;
        usleep((useconds_t)(wait * 1000.0));
        return [self sendTapAtPointLocked:point error:localError];
    } error:error];
}

- (BOOL)dragAlongPoints:(NSArray<NSValue *> *)points
           holdDuration:(NSTimeInterval)holdMs
           moveDuration:(NSTimeInterval)moveMs
                  steps:(NSInteger)steps
                  error:(NSString **)error {
    return [self performLocked:^BOOL(NSString **localError) {
        if (points.count < 2) {
            if (localError) *localError = @"拖拽至少需要两个点";
            return NO;
        }
        if (![self screenStateAllowsInjection:localError]) return NO;
        NSTimeInterval hold = holdMs > 0 ? holdMs : 500;
        NSTimeInterval move = moveMs > 0 ? moveMs : 300;
        NSInteger total = steps > 0 ? steps : 20;
        NSMutableArray<NSNumber *> *distances = [NSMutableArray array];
        double totalDistance = 0;
        CGPoint previous = [points.firstObject CGPointValue];
        for (NSUInteger i = 1; i < points.count; i++) {
            CGPoint point = [points[i] CGPointValue];
            double distance = fabs(point.x - previous.x) + fabs(point.y - previous.y);
            if (distance < 1.0) distance = 1.0;
            [distances addObject:@(distance)];
            totalDistance += distance;
            previous = point;
        }
        NSInteger holdSteps = MAX((NSInteger)2, (NSInteger)(hold / 50.0));
        useconds_t holdDelay = (useconds_t)(hold * 1000.0 / holdSteps);
        CGPoint start = [points.firstObject CGPointValue];
        if (![self sendTouchAtPoint:start phase:ODHIDTouchPhaseBegan error:localError]) return NO;
        usleep(holdDelay);
        for (NSInteger i = 1; i < holdSteps; i++) {
            if (![self sendTouchAtPoint:start phase:ODHIDTouchPhaseMoved error:localError]) {
                [self sendTouchAtPoint:start phase:ODHIDTouchPhaseEnded error:NULL];
                return NO;
            }
            usleep(holdDelay);
        }
        previous = start;
        for (NSUInteger segment = 1; segment < points.count; segment++) {
            CGPoint next = [points[segment] CGPointValue];
            NSInteger segmentSteps = MAX((NSInteger)1,
                (NSInteger)llround((double)total * distances[segment - 1].doubleValue / totalDistance));
            useconds_t delay = (useconds_t)(MAX(1.0, move) * 1000.0 / MAX((NSInteger)1, total));
            for (NSInteger i = 1; i <= segmentSteps; i++) {
                CGFloat t = (CGFloat)i / (CGFloat)segmentSteps;
                CGPoint point = CGPointMake(previous.x + (next.x - previous.x) * t,
                                            previous.y + (next.y - previous.y) * t);
                if (![self sendTouchAtPoint:point phase:ODHIDTouchPhaseMoved error:localError]) {
                    [self sendTouchAtPoint:point phase:ODHIDTouchPhaseEnded error:NULL];
                    return NO;
                }
                if (i < segmentSteps) usleep(delay);
            }
            previous = next;
        }
        usleep(10 * 1000);
        return [self sendTouchAtPoint:previous phase:ODHIDTouchPhaseEnded error:localError];
    } error:error];
}

- (BOOL)postKeyboardEventWithPage:(uint32_t)page
                             usage:(uint32_t)usage
                              down:(BOOL)down
                             error:(NSString **)error {
    IOHIDEventRef event = IOHIDEventCreateKeyboardEvent(
        kCFAllocatorDefault, mach_absolute_time(), page, usage, down, 0);
    if (event == NULL) {
        if (error) *error = @"cannot create keyboard HID event";
        return NO;
    }
    IOHIDEventSetIntegerValue(event, 4, 1);
    BOOL ok = [self postEvent:event error:error];
    CFRelease(event);
    return ok;
}

- (BOOL)pressButton:(ODHIDButton)button
          durationMs:(NSTimeInterval)durationMs
               error:(NSString **)error {
    uint32_t usage = 0;
    switch (button) {
        case ODHIDButtonVolumeUp: usage = kODHIDUsageConsumerVolumeIncrement; break;
        case ODHIDButtonVolumeDown: usage = kODHIDUsageConsumerVolumeDecrement; break;
        case ODHIDButtonPower: usage = kODHIDUsageConsumerPower; break;
        case ODHIDButtonHome: usage = kODHIDUsageConsumerMenu; break;
        case ODHIDButtonMute: usage = kODHIDUsageConsumerMute; break;
        default: break;
    }
    if (usage == 0) {
        if (error) *error = @"未知按键";
        return NO;
    }
    return [self performLocked:^BOOL(NSString **localError) {
        if (self.touchscreenSenderID == 0) {
            self.touchscreenSenderID = ODHIDTouchscreenSenderID(self.client);
        }
        NSTimeInterval duration = durationMs > 0 ? durationMs : 100;
        if (![self postKeyboardEventWithPage:kODHIDPageConsumer usage:usage down:YES error:localError]) return NO;
        usleep((useconds_t)(duration * 1000.0));
        return [self postKeyboardEventWithPage:kODHIDPageConsumer usage:usage down:NO error:localError];
    } error:error];
}

- (BOOL)pressKey:(NSString *)keyName error:(NSString **)error {
    NSString *key = keyName.lowercaseString;
    uint32_t usage = 0;
    if ([key isEqualToString:@"enter"] || [key isEqualToString:@"return"]) usage = kODHIDUsageKeyboardReturnOrEnter;
    else if ([key isEqualToString:@"tab"]) usage = kODHIDUsageKeyboardTab;
    else if ([key isEqualToString:@"delete"] || [key isEqualToString:@"del"]) usage = kODHIDUsageKeyboardDeleteForward;
    else if ([key isEqualToString:@"backspace"]) usage = kODHIDUsageKeyboardDeleteOrBackspace;
    else if ([key isEqualToString:@"space"]) usage = kODHIDUsageKeyboardSpacebar;
    else if ([key isEqualToString:@"up"]) usage = kODHIDUsageKeyboardUpArrow;
    else if ([key isEqualToString:@"down"]) usage = kODHIDUsageKeyboardDownArrow;
    else if ([key isEqualToString:@"left"]) usage = kODHIDUsageKeyboardLeftArrow;
    else if ([key isEqualToString:@"right"]) usage = kODHIDUsageKeyboardRightArrow;
    else if ([key isEqualToString:@"escape"] || [key isEqualToString:@"esc"]) usage = kODHIDUsageKeyboardEscape;
    if (usage == 0) {
        if (error) *error = [NSString stringWithFormat:@"Unknown key: %@", keyName];
        return NO;
    }
    return [self performLocked:^BOOL(NSString **localError) {
        if (![self screenStateAllowsInjection:localError]) return NO;
        if (![self postKeyboardEventWithPage:kODHIDPageKeyboard usage:usage down:YES error:localError]) return NO;
        usleep(50 * 1000);
        return [self postKeyboardEventWithPage:kODHIDPageKeyboard usage:usage down:NO error:localError];
    } error:error];
}

- (BOOL)typeASCIICharacters:(NSString *)text delayMs:(NSTimeInterval)delayMs error:(NSString **)error {
    for (NSUInteger index = 0; index < text.length; index++) {
        BOOL shift = NO;
        NSInteger usage = ODHIDKeyboardUsageForCharacter([text characterAtIndex:index], &shift);
        if (usage == 0) {
            if (error) *error = [NSString stringWithFormat:@"Unsupported ASCII character U+%04X",
                                 [text characterAtIndex:index]];
            return NO;
        }
        if (shift && ![self postKeyboardEventWithPage:kODHIDPageKeyboard
                                                usage:kODHIDUsageKeyboardLeftShift down:YES error:error]) return NO;
        if (![self postKeyboardEventWithPage:kODHIDPageKeyboard usage:(uint32_t)usage down:YES error:error]) {
            return NO;
        }
        usleep(20 * 1000);
        if (![self postKeyboardEventWithPage:kODHIDPageKeyboard usage:(uint32_t)usage down:NO error:error]) {
            return NO;
        }
        if (shift && ![self postKeyboardEventWithPage:kODHIDPageKeyboard
                                                usage:kODHIDUsageKeyboardLeftShift down:NO error:error]) return NO;
        if (delayMs > 0) usleep((useconds_t)(delayMs * 1000.0));
    }
    return YES;
}

- (BOOL)sendText:(NSString *)text
       chunkSize:(NSUInteger)chunkSize
         delayMs:(NSTimeInterval)delayMs
           error:(NSString **)error {
    if (text.length == 0) {
        if (error) *error = @"Empty text";
        return NO;
    }
    return [self performLocked:^BOOL(NSString **localError) {
        if (![self screenStateAllowsInjection:localError]) return NO;
        NSUInteger dispatched = 0;
        NSUInteger index = 0;
        NSUInteger limit = chunkSize > 0 ? chunkSize : text.length;
        while (index < text.length) {
            NSUInteger chunkStart = index;
            NSUInteger chunkLength = 0;
            while (index < text.length) {
                NSRange characterRange = [text rangeOfComposedCharacterSequenceAtIndex:index];
                if (chunkLength > 0 && chunkLength + characterRange.length > limit) break;
                index = NSMaxRange(characterRange);
                chunkLength += characterRange.length;
            }
            NSString *piece = [text substringWithRange:NSMakeRange(chunkStart, chunkLength)];
            NSData *payload = [piece dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
            IOHIDEventRef event = IOHIDEventCreateUnicodeEvent(
                kCFAllocatorDefault, mach_absolute_time(),
                payload.bytes, (uint32_t)payload.length, kODHIDUnicodeEncodingUTF16LE, 0);
            if (event == NULL) {
                if (dispatched > 0) {
                    if (localError) *localError = [NSString stringWithFormat:
                        @"Text partially dispatched after %lu characters; check the field before sending more text.",
                        (unsigned long)dispatched];
                    return NO;
                }
                break;
            }
            IOHIDEventSetIntegerValue(event, 4, 1);
            BOOL posted = [self postEvent:event error:localError];
            CFRelease(event);
            if (!posted) return NO;
            dispatched += piece.length;
            if (index < text.length && delayMs > 0) usleep((useconds_t)(delayMs * 1000.0));
        }
        if (dispatched > 0) {
            if (dispatched < text.length) {
                if (localError) *localError = [NSString stringWithFormat:
                    @"Text partially dispatched after %lu characters; check the field before sending more text.",
                    (unsigned long)dispatched];
                return NO;
            }
            return YES;
        }
        for (NSUInteger i = 0; i < text.length; i++) {
            if ([text characterAtIndex:i] > 0x7F) {
                if (localError) *localError = @"IOHID Unicode text input failed; HID fallback only supports ASCII keyboard characters";
                return NO;
            }
        }
        return [self typeASCIICharacters:text delayMs:MAX(delayMs, 10.0) error:localError];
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
