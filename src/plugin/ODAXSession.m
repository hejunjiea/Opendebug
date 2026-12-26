// Matching semantics adapted from ios-mcp MCPServer.m (MIT); see docs/merge/02-licenses.md.
#import "ODAXSession.h"
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>

NSString *ODAXClassifyElementType(id value) {
    if ([value isKindOfClass:NSNumber.class]) {
        // Legacy numeric contract. Native AX attributes can instead expose a UIKit class name.
        return @{@9: @"button", @10: @"radioButton", @13: @"checkBox", @40: @"switch",
                 @48: @"textField", @49: @"secureTextField", @51: @"slider",
                 @52: @"picker", @54: @"segmentedControl"}[value] ?: @"element";
    }
    if (![value isKindOfClass:NSString.class]) return @"element";
    NSString *name = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([name hasPrefix:@"AX"] && name.length > 2) name = [name substringFromIndex:2];
    if (!name.length) return @"element";
    if (ODAXElementTypeIsClickable(name)) return name;
    // A native class-name hint, not a promise that the element is enabled or that an action has an effect.
    // Check the more specific suffixes before generic containers such as _UITableViewCellSeparatorView.
    if ([name hasSuffix:@"Cell"]) return @"cell";
    if ([name hasSuffix:@"Button"]) return @"button";
    if ([name hasSuffix:@"SecureTextField"]) return @"secureTextField";
    if ([name hasSuffix:@"TextField"] || [name hasSuffix:@"SearchField"]) return @"textField";
    if ([name hasSuffix:@"SegmentedControl"]) return @"segmentedControl";
    if ([name hasSuffix:@"Slider"]) return @"slider";
    if ([name isEqual:@"UISwitch"] || [name hasSuffix:@"Switch"]) return @"switch";
    if ([name isEqual:@"UIPickerView"] || [name isEqual:@"UIPicker"]) return @"picker";
    return @"element";
}

BOOL ODAXElementTypeIsClickable(NSString *type) {
    return [@[@"button", @"radioButton", @"checkBox", @"switch", @"textField", @"secureTextField",
              @"slider", @"picker", @"segmentedControl", @"cell"] containsObject:type ?: @""];
}

static BOOL ODAXReadRect(id object, CGRect *out) {
    if (![object isKindOfClass:[NSDictionary class]]) return NO;
    double v[4]; NSArray *keys = @[@"x", @"y", @"width", @"height"];
    for (NSUInteger i = 0; i < 4; i++) {
        id n = object[keys[i]];
        if (![n isKindOfClass:[NSNumber class]] || CFGetTypeID((__bridge CFTypeRef)n) == CFBooleanGetTypeID()) return NO;
        v[i] = [n doubleValue]; if (!isfinite(v[i])) return NO;
    }
    if (v[2] <= 0 || v[3] <= 0) return NO;
    *out = CGRectMake(v[0], v[1], v[2], v[3]); return YES;
}
static NSDictionary *ODAXRectJSON(CGRect r) {
    return @{@"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height)};
}
NSArray<NSDictionary *> *ODAXCompactElements(NSArray<NSDictionary *> *nodes, NSDictionary *bounds) {
    NSMutableArray *result = [NSMutableArray array]; CGRect screen;
    if (!ODAXReadRect(bounds, &screen)) return result;
    for (id raw in nodes) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *node = [raw mutableCopy];
        NSMutableArray *texts = [NSMutableArray array];
        for (NSString *key in @[@"text", @"label", @"title", @"identifier", @"value"]) {
            id value = node[key];
            if ([value isKindOfClass:[NSString class]] && [value length] && ![texts containsObject:value]) [texts addObject:value];
        }
        if ([node[@"aliases"] isKindOfClass:[NSArray class]]) {
            for (id value in node[@"aliases"]) if ([value isKindOfClass:[NSString class]] && [value length] && ![texts containsObject:value]) [texts addObject:value];
        }
        node[@"text"] = texts.firstObject ?: @""; node[@"aliases"] = texts;
        NSString *declaredType = node[@"type"];
        NSString *type = declaredType;
        if (![type isEqual:@"control"] && ![type isEqual:@"element"]) {
            BOOL actionable = node[@"clickable"] ? [node[@"clickable"] boolValue] : ODAXElementTypeIsClickable(ODAXClassifyElementType(declaredType));
            type = actionable ? @"control" : @"element";
        }
        node[@"type"] = type;
        if (!node[@"clickable"]) node[@"clickable"] = @([type isEqual:@"control"]);
        [node removeObjectForKey:@"visible_rect"]; [node removeObjectForKey:@"tap_point"];
        CGRect frame;
        if (ODAXReadRect(node[@"frame"] ?: node[@"rect"], &frame)) {
            node[@"rect"] = ODAXRectJSON(frame);
            CGRect visible = CGRectIntersection(frame, screen);
            if (!CGRectIsNull(visible) && !CGRectIsEmpty(visible) && ![node[@"hidden"] boolValue]) {
                node[@"visible_rect"] = ODAXRectJSON(visible);
                node[@"tap_point"] = @{@"x": @(CGRectGetMidX(visible)), @"y": @(CGRectGetMidY(visible))};
            }
        }
        [result addObject:node];
    }
    return result;
}
NSArray<NSDictionary *> *ODAXMatchingElements(NSArray<NSDictionary *> *elements, NSDictionary *params) {
    NSString *identifier = [params[@"identifier"] isKindOfClass:[NSString class]] ? params[@"identifier"] : nil;
    NSString *needle = identifier.length ? identifier : params[@"text"];
    BOOL exact = identifier.length || [params[@"match"] isEqual:@"exact"];
    NSString *role = params[@"role"]; NSMutableArray *matches = [NSMutableArray array];
    for (NSDictionary *element in elements) {
        if (!element[@"visible_rect"]) continue;
        if (role.length && ![element[@"type"] isEqual:role]) continue;
        BOOL matched = !needle.length;
        for (NSString *text in needle.length ? element[@"aliases"] : @[]) {
            if (exact ? [text isEqualToString:needle] : ([text rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound)) { matched = YES; break; }
        }
        if (matched) [matches addObject:element];
    }
    return matches;
}
NSDictionary *ODAXElementSummary(NSDictionary *element) {
    NSMutableDictionary *summary = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"text", @"type", @"clickable"]) if (element[key]) summary[key] = element[key];
    summary[@"rect"] = element[@"visible_rect"] ?: element[@"rect"] ?: @{};
    return summary;
}

@implementation ODAXSession {
    id<ODAXBackend> _backend;
    dispatch_queue_t _queue;
    NSUInteger _leases, _generation, _queryCount, _activationCount, _restoreCount;
    NSTimeInterval _idleTimeout, _lastQueryMs;
    BOOL _active;
}
+ (instancetype)sharedSession {
    static ODAXSession *session; static dispatch_once_t once;
    dispatch_once(&once, ^{ session = [[self alloc] initWithBackend:[ODAXRuntime new] idleTimeout:2.0]; });
    return session;
}
- (instancetype)initWithBackend:(id<ODAXBackend>)backend idleTimeout:(NSTimeInterval)seconds {
    if ((self = [super init])) {
        _backend = backend; _idleTimeout = MAX(0.01, seconds);
        _queue = dispatch_queue_create("com.tanyou.opendebug.ax-session", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}
- (BOOL)acquire:(NSString **)error {
    // Runtime 后端会派发到主队列；阻止从主线程等待 session 队列形成死锁。
    if ([NSThread isMainThread]) { if (error) *error = @"AX query must run off the main thread"; return NO; }
    __block BOOL ok = YES; __block NSString *reason = nil;
    dispatch_sync(_queue, ^{
        self->_generation++;
        if (!self->_active) {
            @try {
                ok = [self->_backend activate:&reason];
                if (ok) { self->_active = YES; self->_activationCount++; }
            } @catch (NSException *exception) {
                ok = NO; reason = exception.reason ?: @"AX activation exception";
            }
            if (!ok) { @try { [self->_backend restore]; } @catch (NSException *exception) { (void)exception; } }
        }
        if (ok) self->_leases++;
    });
    if (!ok && error) *error = reason ?: @"AX activation failed";
    return ok;
}
- (void)releaseLease {
    dispatch_sync(_queue, ^{
        if (!self->_leases) return;
        self->_leases--; NSUInteger generation = ++self->_generation;
        if (self->_leases) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self->_idleTimeout * NSEC_PER_SEC)), self->_queue, ^{
            if (!self->_leases && self->_generation == generation && self->_active) {
                @try { [self->_backend restore]; self->_active = NO; self->_restoreCount++; }
                @catch (NSException *exception) { (void)exception; }
            }
        });
    });
}
- (NSArray<NSDictionary *> *)queryForRequest:(ODRequest *)request error:(NSString **)error {
    if ([NSThread isMainThread]) { if (error) *error = @"AX query must run off the main thread"; return nil; }
    __block NSArray *result = nil; __block NSString *reason = nil;
    dispatch_sync(_queue, ^{
        if (request.isCancelled) { reason = @"cancelled"; return; }
        if (!self->_active || !self->_leases) { reason = @"AX lease required"; return; }
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        @try {
        NSArray *nodes = [self->_backend elementsWithMaxDepth:64 error:&reason];
        self->_queryCount++; self->_lastQueryMs = (NSProcessInfo.processInfo.systemUptime - start) * 1000;
        if (request.isCancelled) { reason = @"cancelled"; return; }
        if (nodes) {
            NSDictionary *bounds = [self->_backend diagnostics][@"screen_bounds"];
            CGRect screen;
            if (!ODAXReadRect(bounds, &screen)) { reason = @"AX screen bounds unavailable"; return; }
            result = ODAXCompactElements(nodes, bounds);
        }
        } @catch (NSException *exception) { reason = exception.reason ?: @"AX query exception"; result = nil; }
    });
    if (!result && error) *error = reason ?: @"AX query failed";
    return result;
}
- (NSDictionary *)diagnostics {
    __block NSDictionary *result;
    dispatch_sync(_queue, ^{
        result = @{@"active": @(self->_active), @"leases": @(self->_leases), @"idle_timeout_ms": @(self->_idleTimeout * 1000),
                   @"query_count": @(self->_queryCount), @"activation_count": @(self->_activationCount), @"restore_count": @(self->_restoreCount),
                   @"last_query_ms": @(self->_lastQueryMs), @"runtime": [self->_backend diagnostics] ?: @{}};
    }); return result;
}
- (void)restoreIfIdle {
    if ([NSThread isMainThread]) return;
    dispatch_sync(_queue, ^{
        if (self->_leases || !self->_active) return;
        ++self->_generation;
        @try { [self->_backend restore]; self->_active = NO; self->_restoreCount++; }
        @catch (NSException *exception) { (void)exception; }
    });
}
@end
