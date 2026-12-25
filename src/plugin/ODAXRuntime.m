/*
 * AX symbols/numeric attribute IDs informed by ios-mcp/src/accessibility and
 * ios-mcp/src/private/AXPrivate.h. Reduced independent adapter; MIT attribution:
 * Copyright (c) 2026 witchan
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
#import "ODAXRuntime.h"
#import <CoreGraphics/CoreGraphics.h>
#import <dispatch/dispatch.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <math.h>
#import <string.h>
#import <unistd.h>

typedef const struct __ODAXElement *ODAXElementRef;
typedef int32_t ODAXError;
static const NSUInteger ODAXNodeLimit = 2048;
static const NSTimeInterval ODAXDeadline = 1.25;

typedef struct {
    ODAXElementRef (*createApplication)(pid_t);
    ODAXError (*copyValue)(ODAXElementRef, CFStringRef, CFTypeRef *);
    ODAXError (*copyValues)(ODAXElementRef, CFArrayRef, uint32_t, CFArrayRef *);
    ODAXError (*setTimeout)(ODAXElementRef, float);
    CFTypeID (*elementTypeID)(void);
    CFTypeID (*valueTypeID)(void);
    int (*valueGetType)(CFTypeRef);
    bool (*valueGetValue)(CFTypeRef, int, void *);
    BOOL (*applicationEnabled)(void);
    void (*setApplicationEnabled)(BOOL);
    BOOL (*usageConfirmed)(void);
    void (*setUsageConfirmed)(BOOL);
    BOOL (*voiceOverEnabled)(void);
    void (*setRequestingClient)(uint32_t);
    void (*addAssociatedPid)(pid_t, pid_t, int);
    BOOL (*isPidAssociated)(pid_t);
    BOOL (*isPidAssociatedWithDisplayType)(pid_t, int);
} ODAXSymbols;
static ODAXSymbols AX;
static void *ODAXHandles[32];
static NSUInteger ODAXHandleCount;
static NSUInteger ODAXBoundHandle;
// Process-wide ownership; accessed only on main, shared by all backend instances.
static NSUInteger AXUsers;
static BOOL AXOwnApplication, AXOwnUsage;

static void *ODAXDlsym(void *handle, const char *name, const char *alternate) {
    void *p = handle ? dlsym(handle, name) : NULL;
    return p ?: ((handle && alternate) ? dlsym(handle, alternate) : NULL);
}
static void *ODAXSymbol(const char *name, const char *alternate) {
    void *p = ODAXDlsym(RTLD_DEFAULT, name, alternate);
    for (NSUInteger i = 0; !p && i < ODAXHandleCount; i++) {
        p = dlsym(ODAXHandles[i], name);
        if (!p && alternate) p = dlsym(ODAXHandles[i], alternate);
    }
    return p;
}
static void ODAXKeepHandle(void *handle) {
    if (!handle) return;
    for (NSUInteger i = 0; i < ODAXHandleCount; i++) {
        if (ODAXHandles[i] == handle) return;
    }
    if (ODAXHandleCount < 32) ODAXHandles[ODAXHandleCount++] = handle;
}
static void ODAXLoad(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // RTLD_DEFAULT alone misses this runtime's private automation handshake.
        // Bind against accessibility images explicitly as well as promoting them.
        NSArray<NSString *> *paths = @[
            @"/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
            @"/System/Library/PrivateFrameworks/AXRuntime.framework/AXRuntime",
            @"/System/Library/Frameworks/Accessibility.framework/Accessibility",
            @"/System/Library/PrivateFrameworks/Accessibility.framework/Accessibility",
            @"/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            @"/System/Library/Frameworks/HIServices.framework/HIServices",
            @"/System/Library/PrivateFrameworks/AXFrontBoardUtils.framework/AXFrontBoardUtils",
            @"/System/Library/PrivateFrameworks/AccessibilityUtilities.framework/AccessibilityUtilities",
            @"/usr/lib/libAccessibility.dylib"
        ];
        for (NSString *path in paths) {
            ODAXKeepHandle(dlopen(path.UTF8String, RTLD_NOW | RTLD_GLOBAL));
        }
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *image = _dyld_get_image_name(i);
            if (!image) continue;
            NSString *name = [[NSString stringWithUTF8String:image] lowercaseString];
            if (![name containsString:@"hiservices"] && ![name containsString:@"applicationservices"] &&
                ![name containsString:@"accessibility"] && ![name containsString:@"axruntime"]) continue;
            void *handle = dlopen(image, RTLD_NOW | RTLD_GLOBAL | RTLD_NOLOAD);
            if (!handle) handle = dlopen(image, RTLD_NOW | RTLD_GLOBAL);
            ODAXKeepHandle(handle);
        }
        // Bind the core transport and its private automation handshake from
        // the same accessibility image, rather than mixing public wrappers
        // with private client/association state from unrelated loaders.
        NSUInteger scoreBest = 0, chosen = ODAXHandleCount;
        for (NSUInteger i = 0; i < ODAXHandleCount; i++) {
            void *h = ODAXHandles[i];
            NSUInteger score = ODAXDlsym(h, "AXUIElementCreateApplication", "_AXUIElementCreateAppElementWithPid") ? 1 : 0;
            score += ODAXDlsym(h, "AXUIElementCopyAttributeValue", NULL) ? 1 : 0;
            score += ODAXDlsym(h, "__AXSetRequestingClient", "_AXSetRequestingClient") ? 2 : 0;
            score += ODAXDlsym(h, "_AXAddAssociatedPid", NULL) ? 1 : 0;
            if (score > scoreBest) { scoreBest = score; chosen = i; }
        }
        if (chosen < ODAXHandleCount) {
            void *h = ODAXHandles[chosen];
            ODAXBoundHandle = chosen + 1;
            AX.createApplication = ODAXDlsym(h, "AXUIElementCreateApplication", "_AXUIElementCreateAppElementWithPid");
            AX.copyValue = ODAXDlsym(h, "AXUIElementCopyAttributeValue", NULL);
            AX.copyValues = ODAXDlsym(h, "AXUIElementCopyMultipleAttributeValues", NULL);
            AX.setTimeout = ODAXDlsym(h, "AXUIElementSetMessagingTimeout", NULL);
            AX.setRequestingClient = ODAXDlsym(h, "__AXSetRequestingClient", "_AXSetRequestingClient");
            AX.addAssociatedPid = ODAXDlsym(h, "_AXAddAssociatedPid", NULL);
            AX.isPidAssociated = ODAXDlsym(h, "_AXIsPidAssociated", NULL);
            AX.isPidAssociatedWithDisplayType = ODAXDlsym(h, "_AXIsPidAssociatedWithDisplayType", NULL);
        }
        if (!AX.createApplication) AX.createApplication = ODAXSymbol("AXUIElementCreateApplication", "_AXUIElementCreateAppElementWithPid");
        if (!AX.copyValue) AX.copyValue = ODAXSymbol("AXUIElementCopyAttributeValue", NULL);
        if (!AX.copyValues) AX.copyValues = ODAXSymbol("AXUIElementCopyMultipleAttributeValues", NULL);
        if (!AX.setTimeout) AX.setTimeout = ODAXSymbol("AXUIElementSetMessagingTimeout", NULL);
        AX.elementTypeID = ODAXSymbol("AXUIElementGetTypeID", NULL);
        AX.valueTypeID = ODAXSymbol("AXValueGetTypeID", NULL);
        AX.valueGetType = ODAXSymbol("AXValueGetType", NULL);
        AX.valueGetValue = ODAXSymbol("AXValueGetValue", NULL);
        AX.applicationEnabled = ODAXSymbol("_AXSApplicationAccessibilityEnabled", "__AXSApplicationAccessibilityEnabled");
        AX.setApplicationEnabled = ODAXSymbol("_AXSApplicationAccessibilitySetEnabled", "__AXSApplicationAccessibilitySetEnabled");
        AX.usageConfirmed = ODAXSymbol("_AXSVoiceOverTouchUsageConfirmed", "__AXSVoiceOverTouchUsageConfirmed");
        AX.setUsageConfirmed = ODAXSymbol("_AXSVoiceOverTouchSetUsageConfirmed", "__AXSVoiceOverTouchSetUsageConfirmed");
        AX.voiceOverEnabled = ODAXSymbol("_AXSVoiceOverTouchEnabled", "__AXSVoiceOverTouchEnabled");
        if (!AX.setRequestingClient) AX.setRequestingClient = ODAXSymbol("__AXSetRequestingClient", "_AXSetRequestingClient");
        if (!AX.addAssociatedPid) AX.addAssociatedPid = ODAXSymbol("_AXAddAssociatedPid", NULL);
        if (!AX.isPidAssociated) AX.isPidAssociated = ODAXSymbol("_AXIsPidAssociated", NULL);
        if (!AX.isPidAssociatedWithDisplayType) AX.isPidAssociatedWithDisplayType = ODAXSymbol("_AXIsPidAssociatedWithDisplayType", NULL);
    });
}

// Gate lifetime outlives the caller. Never capture an out-error pointer in a block.
@interface ODAXCall : NSObject
@property BOOL cancelled;
@property BOOL finished;
@property (strong) id result;
@property (copy) NSString *error;
@property (copy) NSString *diagnostic;
@property NSTimeInterval deadline;
@end
@implementation ODAXCall
@end

static BOOL ODAXExpired(ODAXCall *call) {
    @synchronized (call) {
        return call.cancelled || NSProcessInfo.processInfo.systemUptime >= call.deadline;
    }
}
static id ODAXObject(id object, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:sel]) return nil;
    NSMethodSignature *signature = [object methodSignatureForSelector:sel];
    if (signature.numberOfArguments != 2 || signature.methodReturnType[0] != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, sel);
}
static pid_t ODAXIntegerPID(id object, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:sel]) return 0;
    NSMethodSignature *signature = [object methodSignatureForSelector:sel];
    if (signature.numberOfArguments != 2 || signature.methodReturnLength > sizeof(long long) ||
        !strchr("iIqQ", signature.methodReturnType[0])) return 0;
    long long raw = 0;
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = object;
    invocation.selector = sel;
    [invocation invoke];
    [invocation getReturnValue:&raw];
    return raw > 0 && raw <= 999999 ? (pid_t)raw : 0;
}
static pid_t ODAXFrontmostPID(NSString **diagnostic) {
    // The FrontBoard focused-PID C function returned garbage on iOS 17.2.1.
    // Use the focused SBApplication object instead: its processState.pid
    // accessor has a normal Objective-C int signature.
    id app = ODAXObject(NSClassFromString(@"UIApplication"), @"sharedApplication");
    id front = ODAXObject(app, @"_accessibilityFrontMostApplication");
    pid_t pid = ODAXIntegerPID(front, @"processIdentifier");
    if (pid <= 0) pid = ODAXIntegerPID(front, @"pid");
    if (pid <= 0) pid = ODAXIntegerPID(ODAXObject(front, @"processState"), @"pid");
    NSString *source = pid > 0 ? @"SBApplication.processState.pid" : @"unavailable";
    if (pid <= 0) {
        Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
        id workspace = ODAXObject((id)workspaceClass, @"defaultWorkspace");
        front = ODAXObject(workspace, @"frontmostApplication");
        pid = ODAXIntegerPID(front, @"processIdentifier");
        if (pid <= 0) pid = ODAXIntegerPID(front, @"pid");
        if (pid <= 0) pid = ODAXIntegerPID(ODAXObject(front, @"processState"), @"pid");
        if (pid > 0) source = @"LSApplicationWorkspace.frontmostApplication";
    }
    if (diagnostic) *diagnostic = source;
    return pid; // Never invent SpringBoard/getpid as a foreground-app identity.
}
static void ODAXAssociateRemotePID(pid_t remote) {
    if (!AX.addAssociatedPid || !AX.isPidAssociated || remote <= 0) return;
    pid_t local = getpid();
    BOOL remoteAny = AX.isPidAssociated(remote);
    BOOL localAny = AX.isPidAssociated(local);
    BOOL remoteMain = AX.isPidAssociatedWithDisplayType ? AX.isPidAssociatedWithDisplayType(remote, 1) : remoteAny;
    BOOL localMain = AX.isPidAssociatedWithDisplayType ? AX.isPidAssociatedWithDisplayType(local, 1) : localAny;
    if (!remoteMain) AX.addAssociatedPid(local, remote, 1);
    if (!localMain) AX.addAssociatedPid(remote, local, 1);
    if (!remoteAny) AX.addAssociatedPid(local, remote, 0);
    if (!localAny) AX.addAssociatedPid(remote, local, 0);
}
static id ODAXCopy(ODAXElementRef element, CFStringRef attribute, ODAXError *status) {
    CFTypeRef value = NULL;
    if (AX.setRequestingClient) AX.setRequestingClient(2);
    ODAXError code = AX.copyValue(element, attribute, &value);
    if (status) *status = code;
    if (code != 0) { if (value) CFRelease(value); return nil; }
    return value ? CFBridgingRelease(value) : nil;
}
static NSString *ODAXString(id value) {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return nil;
}
static BOOL ODAXRect(id value, CGRect *rect) {
    CGRect result;
    if (AX.valueTypeID && AX.valueGetType && AX.valueGetValue && value &&
        CFGetTypeID((__bridge CFTypeRef)value) == AX.valueTypeID() &&
        AX.valueGetType((__bridge CFTypeRef)value) == 3) {
        if (!AX.valueGetValue((__bridge CFTypeRef)value, 3, &result)) return NO;
    } else if ([value isKindOfClass:NSValue.class] && !strcmp([value objCType], @encode(CGRect))) {
        [value getValue:&result size:sizeof(result)];
    } else if ([value isKindOfClass:NSDictionary.class]) {
        for (NSString *key in @[@"x", @"y", @"width", @"height"])
            if (![value[key] isKindOfClass:NSNumber.class]) return NO;
        result = CGRectMake([value[@"x"] doubleValue], [value[@"y"] doubleValue],
                            [value[@"width"] doubleValue], [value[@"height"] doubleValue]);
    } else if ([value isKindOfClass:NSString.class]) {
        NSScanner *scanner = [NSScanner scannerWithString:value];
        double x, y, w, h;
        if (![scanner scanString:@"{{" intoString:NULL] || ![scanner scanDouble:&x] ||
            ![scanner scanString:@"," intoString:NULL] || ![scanner scanDouble:&y] ||
            ![scanner scanString:@"}, {" intoString:NULL] || ![scanner scanDouble:&w] ||
            ![scanner scanString:@"," intoString:NULL] || ![scanner scanDouble:&h] ||
            ![scanner scanString:@"}}" intoString:NULL] || !scanner.isAtEnd) return NO;
        result = CGRectMake(x, y, w, h);
    } else return NO;
    if (!isfinite(result.origin.x) || !isfinite(result.origin.y) ||
        !isfinite(result.size.width) || !isfinite(result.size.height) ||
        result.size.width < 0 || result.size.height < 0) return NO;
    *rect = result;
    return YES;
}
static BOOL ODAXScreenBounds(CGRect *bounds) {
    id screen = ODAXObject(NSClassFromString(@"UIScreen"), @"mainScreen");
    SEL selector = NSSelectorFromString(@"bounds");
    NSMethodSignature *signature = [screen methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 ||
        signature.methodReturnLength != sizeof(CGRect) ||
        strcmp(signature.methodReturnType, @encode(CGRect))) return NO;
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = screen;
    invocation.selector = selector;
    [invocation invoke];
    CGRect rect;
    [invocation getReturnValue:&rect];
    if (!isfinite(rect.origin.x) || !isfinite(rect.origin.y) ||
        !isfinite(rect.size.width) || !isfinite(rect.size.height) ||
        rect.size.width <= 0 || rect.size.height <= 0) return NO;
    *bounds = rect;
    return YES;
}
static NSString *ODAXType(id value) {
    if ([value isKindOfClass:NSNumber.class]) {
        // XCUIElementType raw values; preserve unrecognized values separately.
        return @{@9: @"button", @10: @"radioButton", @13: @"checkBox", @40: @"switch",
                 @48: @"textField", @49: @"secureTextField", @51: @"slider",
                 @52: @"picker", @54: @"segmentedControl"}[value] ?: @"element";
    }
    NSString *text = ODAXString(value);
    if (!text.length) return @"element";
    if ([text hasPrefix:@"AX"]) text = [text substringFromIndex:2];
    return text.length ? text : @"element";
}

@interface ODAXRuntime ()
@property BOOL active; // Main-thread only.
@property (strong) NSMutableDictionary *state; // Guarded by @synchronized(self).
@end

@implementation ODAXRuntime
+ (instancetype)sharedRuntime {
    static ODAXRuntime *runtime;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ runtime = [self new]; });
    return runtime;
}
- (instancetype)init {
    if ((self = [super init])) {
        _state = [@{@"active": @NO, @"coverage": @"unknown", @"nodeBudget": @(ODAXNodeLimit),
                    @"coordinateSpace": @"screen_points", @"coordinate_space": @"points",
                    @"runtimeVerifiedOnDevice": @NO,
                    @"voiceOverSettingModified": @NO} mutableCopy];
    }
    return self;
}
- (void)record:(NSDictionary *)values {
    @synchronized (self) { [self.state addEntriesFromDictionary:values]; }
}
- (NSDictionary *)diagnostics {
    @synchronized (self) { return [self.state copy]; }
}
- (id)onMain:(void (^)(ODAXCall *))operation error:(NSString **)error {
    if (error) *error = nil;
    ODAXCall *call = [ODAXCall new];
    call.deadline = NSProcessInfo.processInfo.systemUptime + ODAXDeadline;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    void (^work)(void) = ^{
        @autoreleasepool {
            @try {
                if (!ODAXExpired(call)) operation(call);
                else call.error = @"AX main-thread deadline expired before execution";
            } @catch (NSException *exception) {
                call.error = [@"AX runtime exception: " stringByAppendingString:exception.name];
            }
            // Cancellation of an executing activation must not retain its lease.
            if (ODAXExpired(call)) {
                [self restoreOnMain];
                call.result = nil;
                call.error = @"AX operation timed out; owned activation released";
            }
            @synchronized (call) { call.finished = YES; }
            dispatch_semaphore_signal(done);
        }
    };
    if (NSThread.isMainThread) work();
    else {
        dispatch_async(dispatch_get_main_queue(), work);
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW,
                            (int64_t)((ODAXDeadline + 0.1) * NSEC_PER_SEC))) != 0) {
            @synchronized (call) { call.cancelled = YES; }
            [self record:@{@"coverage": @"unknown", @"lastError": @"AX main-thread timeout",
                          @"cleanupPending": @YES}];
            if (error) *error = @"AX main-thread timeout; in-flight IPC cannot be preempted";
            return nil;
        }
    }
    if (error) *error = call.error;
    if (call.error) [self record:@{@"lastError": call.error}];
    return call.result;
}
- (BOOL)activateOnMain:(ODAXCall *)call {
    ODAXLoad();
    if (!AX.createApplication || !AX.copyValue || !AX.elementTypeID || !AX.setTimeout) {
        call.error = @"Required AXRuntime symbols unavailable (including bounded IPC timeout)";
        return NO;
    }
    if (self.active) return YES;
    // Read-before-write is mandatory. Missing getters never imply an OFF setting.
    if (!AX.applicationEnabled) {
        call.error = @"ApplicationAccessibility baseline unknown; activation not attempted";
        return NO;
    }
    if (ODAXExpired(call)) return NO;
    BOOL enabled = AX.applicationEnabled();
    if (!enabled) {
        if (!AX.setApplicationEnabled || !AX.voiceOverEnabled) {
            call.error = @"AX activation setter or VoiceOver baseline unavailable";
            return NO;
        }
        if (ODAXExpired(call)) return NO;
        // Ownership is registered before invoking a potentially throwing setter.
        AXOwnApplication = YES;
        AX.setApplicationEnabled(YES);
        if (!AX.applicationEnabled()) {
            call.error = @"ApplicationAccessibility activation did not read back enabled";
            [self releaseUnusedSwitches];
            return NO;
        }
    }
    if (AX.usageConfirmed && AX.setUsageConfirmed && !AX.usageConfirmed() &&
        AX.voiceOverEnabled && !AX.voiceOverEnabled() && !ODAXExpired(call)) {
        AXOwnUsage = YES;
        AX.setUsageConfirmed(YES);
    }
    if (ODAXExpired(call)) { [self releaseUnusedSwitches]; return NO; }
    self.active = YES;
    AXUsers++;
    [self record:@{@"active": @YES, @"ownsApplicationAccessibility": @(AXOwnApplication),
                  @"ownsUsageConfirmation": @(AXOwnUsage), @"cleanupPending": @NO,
                  @"lastError": @"", @"activation": @"settings_readback_only"}];
    return YES;
}
- (BOOL)activate:(NSString **)error {
    return [[self onMain:^(ODAXCall *call) {
        call.result = @([self activateOnMain:call]);
        if (![call.result boolValue] && !call.error) call.error = @"AX activation deadline expired";
    } error:error] boolValue];
}
- (void)releaseUnusedSwitches {
    if (AXUsers != 0) return;
    // If the user enabled VoiceOver meanwhile, retaining the switch is deliberate.
    BOOL preserve = !AX.voiceOverEnabled || AX.voiceOverEnabled();
    BOOL pending = NO;
    if (AXOwnUsage && !preserve && AX.setUsageConfirmed && AX.usageConfirmed) {
        AX.setUsageConfirmed(NO);
        if (!AX.usageConfirmed()) AXOwnUsage = NO; else pending = YES;
    }
    if (AXOwnApplication && !preserve && AX.setApplicationEnabled && AX.applicationEnabled) {
        AX.setApplicationEnabled(NO);
        if (!AX.applicationEnabled()) AXOwnApplication = NO; else pending = YES;
    }
    // Ownership transferred to the user: do not turn it off on a future restore.
    if (preserve) { AXOwnApplication = NO; AXOwnUsage = NO; }
    [self record:@{@"restorePreservedVoiceOver": @(preserve), @"cleanupPending": @(pending),
                  @"ownsApplicationAccessibility": @(AXOwnApplication),
                  @"ownsUsageConfirmation": @(AXOwnUsage)}];
}
- (void)restoreOnMain {
    if (self.active) { self.active = NO; if (AXUsers) AXUsers--; }
    [self releaseUnusedSwitches];
    [self record:@{@"active": @NO}];
}
- (void)restore {
    [self onMain:^(ODAXCall *call) { [self restoreOnMain]; call.result = @YES; } error:NULL];
}
- (NSDictionary *)valuesFor:(ODAXElementRef)element call:(ODAXCall *)call {
    NSArray *keys = @[@2001, @2003, @2004, @2006, @5019, @5003];
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    if (AX.copyValues && !ODAXExpired(call)) {
        CFArrayRef raw = NULL;
        ODAXError code = AX.copyValues(element, (__bridge CFArrayRef)keys, 0, &raw);
        id array = raw ? CFBridgingRelease(raw) : nil;
        if (code == 0 && [array isKindOfClass:NSArray.class]) {
            for (NSUInteger i = 0; i < MIN(keys.count, [array count]); i++)
                if (array[i] != NSNull.null) values[keys[i]] = array[i];
        }
    }
    NSArray *names = @[@"AXLabel", @"AXFrame", @"AXTraits", @"AXValue", @"AXIdentifier", @"AXRole"];
    for (NSUInteger i = 0; i < keys.count && !ODAXExpired(call); i++) {
        if (values[keys[i]]) continue;
        id value = ODAXCopy(element, (CFStringRef)(uintptr_t)[keys[i] unsignedIntValue], NULL);
        if (!value && !ODAXExpired(call)) value = ODAXCopy(element, (__bridge CFStringRef)names[i], NULL);
        if (value) values[keys[i]] = value;
    }
    return values;
}
- (NSArray *)childrenFor:(ODAXElementRef)element known:(BOOL *)known call:(ODAXCall *)call {
    *known = NO;
    NSMutableString *diagnostic = [NSMutableString string];
    for (id key in @[@5001, @"AXChildren", @"AXWindows"]) {
        if (ODAXExpired(call)) return nil;
        ODAXError status = -25200;
        CFStringRef attribute = [key isKindOfClass:NSNumber.class] ?
            (CFStringRef)(uintptr_t)[key unsignedIntValue] : (__bridge CFStringRef)key;
        id value = ODAXCopy(element, attribute, &status);
        [diagnostic appendFormat:@"%@=%@(%d);", key, NSStringFromClass([value class]), status];
        if (status == 0 && [value isKindOfClass:NSArray.class]) { *known = YES; return value; }
        if (status == -25212) *known = YES; // Explicit kAXErrorNoValue, not unsupported.
    }
    call.diagnostic = diagnostic;
    return *known ? @[] : nil;
}
- (NSArray<NSDictionary *> *)elementsWithMaxDepth:(NSUInteger)depth error:(NSString **)error {
    return [self onMain:^(ODAXCall *call) {
        [self record:@{@"coverage": @"unknown"}];
        if (![self activateOnMain:call]) return;
        CGRect screenBounds;
        if (!ODAXScreenBounds(&screenBounds)) {
            call.error = @"Screen point-coordinate bounds unknown";
            [self record:@{@"screen_bounds": NSNull.null}];
            return;
        }
        [self record:@{@"screen_bounds": @{@"x": @(screenBounds.origin.x),
                      @"y": @(screenBounds.origin.y), @"width": @(screenBounds.size.width),
                      @"height": @(screenBounds.size.height)}}];
        NSString *identityDiagnostic = nil;
        pid_t pid = ODAXFrontmostPID(&identityDiagnostic);
        [self record:@{@"frontmost_pid": @(pid), @"frontmost_pid_source": identityDiagnostic ?: @""}];
        if (pid <= 0 || ODAXExpired(call)) {
            call.error = [NSString stringWithFormat:@"Frontmost AX application identity unknown (%@)",
                          identityDiagnostic ?: @"no source"];
            return;
        }
        // Match XCTest's automation client before creating the remote element.
        // Attribute copies renew it as well (see ODAXCopy).
        if (AX.setRequestingClient) AX.setRequestingClient(2);
        ODAXAssociateRemotePID(pid);
        ODAXElementRef root = AX.createApplication(pid);
        if (!root) { call.error = @"AX application root unavailable"; return; }
        NSString *context = [NSString stringWithFormat:@"pid=%d source=%@ client=%d associate=%d associated=%d bind=%lu/%lu",
                             pid, identityDiagnostic ?: @"unknown", AX.setRequestingClient != NULL,
                             AX.addAssociatedPid != NULL, AX.isPidAssociated ? AX.isPidAssociated(pid) : 0,
                             (unsigned long)ODAXBoundHandle, (unsigned long)ODAXHandleCount];
        id rootObject = CFBridgingRelease(root);
        NSMutableArray *queue = [NSMutableArray arrayWithObject:@[rootObject, @0]];
        NSMutableArray *nodes = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        NSString *failure = nil;
        NSUInteger cursor = 0, missingFrames = 0;
        while (cursor < queue.count && !ODAXExpired(call)) {
            NSArray *entry = queue[cursor++];
            id object = entry[0];
            NSNumber *level = entry[1];
            if ([seen containsObject:object]) continue;
            [seen addObject:object];
            if (seen.count > ODAXNodeLimit) { failure = @"AX node budget exceeded"; break; }
            ODAXElementRef element = (__bridge ODAXElementRef)object;
            if (CFGetTypeID((__bridge CFTypeRef)object) != AX.elementTypeID()) {
                failure = @"AX child has unrecognized runtime type"; break;
            }
            if (AX.setTimeout(element, 0.08f) != 0) { failure = @"AX IPC timeout could not be set"; break; }
            NSDictionary *values = [self valuesFor:element call:call];
            BOOL childrenKnown = NO;
            NSArray *children = [self childrenFor:element known:&childrenKnown call:call];
            if (!childrenKnown) {
                failure = [NSString stringWithFormat:@"AX child coverage unknown (%@; %@)",
                           call.diagnostic ?: @"no attributes", context];
                break;
            }
            NSString *label = ODAXString(values[@2001]);
            NSString *value = ODAXString(values[@2006]);
            NSString *identifier = ODAXString(values[@5019]);
            CGRect frame;
            BOOL hasFrame = ODAXRect(values[@2003], &frame);
            if (label.length || value.length || identifier.length || (hasFrame && cursor != 1)) {
                if (!hasFrame) missingFrames++;
                else {
                    NSString *type = ODAXType(values[@5003]);
                    NSMutableOrderedSet *aliases = [NSMutableOrderedSet orderedSet];
                    for (NSString *text in @[label ?: @"", value ?: @"", identifier ?: @""])
                        if (text.length) [aliases addObject:text];
                    NSMutableDictionary *node = [@{@"label": label ?: @"", @"value": value ?: @"",
                        @"identifier": identifier ?: @"", @"type": type,
                        @"text": label.length ? label : (value ?: @""), @"aliases": aliases.array,
                        @"frame": @{@"x": @(frame.origin.x), @"y": @(frame.origin.y),
                                   @"width": @(frame.size.width), @"height": @(frame.size.height)},
                        @"depth": level} mutableCopy];
                    if ([values[@2004] isKindOfClass:NSNumber.class]) node[@"traits"] = values[@2004];
                    else node[@"traitsKnown"] = @NO;
                    if (values[@5003]) node[@"rawType"] = ODAXString(values[@5003]) ?: @"unknown";
                    if ([@[@"button", @"radioButton", @"checkBox", @"switch", @"textField",
                           @"secureTextField", @"slider", @"picker", @"segmentedControl"]
                         containsObject:type]) node[@"clickable"] = @YES;
                    [nodes addObject:node];
                }
            }
            if (children.count && level.unsignedIntegerValue >= MIN(depth, (NSUInteger)64)) {
                failure = @"AX depth budget exceeded"; break;
            }
            for (id child in children) {
                if (queue.count >= ODAXNodeLimit) { failure = @"AX node budget exceeded"; break; }
                [queue addObject:@[child, @(level.unsignedIntegerValue + 1)]];
            }
            if (failure) break;
        }
        if (ODAXExpired(call)) failure = @"AX query time budget exceeded";
        if (!failure && missingFrames) failure = @"AX semantic nodes have unknown screen frame";
        [self record:@{@"pid": @(pid), @"nodeCount": @(nodes.count), @"visitedCount": @(seen.count),
                      @"missingFrames": @(missingFrames), @"coverage": failure ? @"partial" : @"complete",
                      @"lastError": failure ?: @"", @"cleanupPending": @NO}];
        call.error = failure;
        if (!failure) call.result = [nodes copy];
    } error:error];
}
@end
