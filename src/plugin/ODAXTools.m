// 五项 AX 工具的纯数据/协作式等待逻辑，平台调用由 session 与 tap block 注入。
// Text matching/result shapes adapted from ios-mcp (MIT), see docs/merge/02-licenses.md.
#import "ODAXTools.h"
#import "ODCapabilitySupport.h"
#import <math.h>
#import <unistd.h>

static double ODAXNow(void) { return NSProcessInfo.processInfo.systemUptime; }
static ODResult *ODAXJSON(NSDictionary *payload, ODCode code) {
    NSString *text = ODSupportJSONText(payload);
    return code == ODCodeOK ? [ODResult okWithPayload:payload message:text] : [ODResult error:code message:text payload:payload];
}
static ODResult *ODAXCancelled(void) { return [ODResult error:ODCodeCancelled message:@"AX request cancelled"]; }
static BOOL ODAXNumber(NSDictionary *p, NSString *key, BOOL required, double def, double *v, NSString **error) {
    if (!ODSupportNumber(p, key, required, def, v, error)) return NO;
    if (!isfinite(*v)) { if (error) *error = [NSString stringWithFormat:@"%@ must be finite", key]; return NO; }
    return YES;
}
static BOOL ODAXInteger(NSDictionary *p, NSString *key, double def, double *v, NSString **error) {
    if (!ODAXNumber(p, key, NO, def, v, error)) return NO;
    if (floor(*v) != *v || fabs(*v) > 2147483647.0) { if (error) *error = [NSString stringWithFormat:@"%@ must be an integer in range", key]; return NO; }
    return YES;
}
static BOOL ODAXValidate(NSString *name, NSDictionary *p, NSString **error) {
    for (NSString *key in @[@"text", @"identifier", @"role", @"match"]) {
        if (p[key] && ![p[key] isKindOfClass:[NSString class]]) { *error = [key stringByAppendingString:@" must be a string"]; return NO; }
    }
    for (NSString *key in @[@"visible_only", @"clickable_only", @"debug"]) {
        id v = p[key];
        if (v && (![v isKindOfClass:[NSNumber class]] || CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID())) { *error = [key stringByAppendingString:@" must be boolean"]; return NO; }
    }
    double v;
    for (NSString *key in @[@"index", @"limit", @"max_elements"]) if (!ODAXInteger(p, key, 0, &v, error)) return NO;
    for (NSString *key in @[@"timeout_ms", @"interval_ms"]) if (!ODAXNumber(p, key, NO, 0, &v, error)) return NO;
    if ([name isEqual:@"get_element_at_point"]) {
        return ODAXNumber(p, @"x", YES, 0, &v, error) && ODAXNumber(p, @"y", YES, 0, &v, error);
    }
    if (![name isEqual:@"get_ui_elements"] && ![p[@"text"] length] && ![p[@"identifier"] length] && ![p[@"role"] length]) {
        *error = @"requires at least one of: text, identifier, role"; return NO;
    }
    return YES;
}
static NSArray *ODAXQuery(ODAXSession *session, ODRequest *request, NSString **error) {
    @try { return [session queryForRequest:request error:error]; }
    @catch (NSException *exception) { *error = [NSString stringWithFormat:@"AX exception: %@", exception.reason ?: exception.name]; return nil; }
}
static ODResult *ODAXQueryError(NSString *error, ODRequest *request) {
    if (request.isCancelled) return ODAXCancelled();
    return [ODResult error:ODCodeUnavailable message:error ?: @"AX query unavailable"];
}
static ODResult *ODAXList(NSDictionary *p, ODRequest *request, ODAXSession *session) {
    NSString *error = nil; NSArray *all = ODAXQuery(session, request, &error);
    if (!all) return ODAXQueryError(error, request);
    BOOL visibleOnly = p[@"visible_only"] ? [p[@"visible_only"] boolValue] : YES;
    BOOL clickableOnly = [p[@"clickable_only"] boolValue];
    NSInteger maxElements = p[@"max_elements"] ? [p[@"max_elements"] integerValue] : 2000;
    NSInteger limit = [p[@"limit"] integerValue]; if (maxElements <= 0) maxElements = 2000;
    maxElements = MIN(maxElements, 2000); if (limit > 0) maxElements = MIN(maxElements, limit);
    NSMutableArray *elements = [NSMutableArray array]; NSUInteger total = 0;
    for (NSDictionary *element in all) {
        if (visibleOnly && !element[@"visible_rect"]) continue;
        if (clickableOnly && ![element[@"clickable"] boolValue]) continue;
        total++; if (elements.count < (NSUInteger)maxElements) [elements addObject:element];
    }
    NSMutableDictionary *payload = [@{@"elements": elements, @"count": @(elements.count), @"total_elements": @(total),
        @"serialized_elements": @(elements.count), @"max_elements": @(maxElements), @"truncated": @(total > elements.count), @"coordinate_space": @"points"} mutableCopy];
    if ([p[@"debug"] boolValue]) payload[@"debug"] = [session diagnostics];
    return ODAXJSON(payload, ODCodeOK);
}
static ODResult *ODAXAtPoint(NSDictionary *p, ODRequest *request, ODAXSession *session) {
    NSString *error = nil; NSArray *all = ODAXQuery(session, request, &error);
    if (!all) return ODAXQueryError(error, request);
    double x = [p[@"x"] doubleValue], y = [p[@"y"] doubleValue], smallest = INFINITY;
    NSDictionary *target = nil;
    // 明确是有界 AX 树的几何候选，不声称完成原生 hit-test 或遮挡判定。
    for (NSDictionary *element in all) {
        NSDictionary *r = element[@"visible_rect"]; if (!r) continue;
        double rx = [r[@"x"] doubleValue], ry = [r[@"y"] doubleValue];
        double w = [r[@"width"] doubleValue], h = [r[@"height"] doubleValue];
        if (x >= rx && y >= ry && x < rx + w && y < ry + h && w * h <= smallest) { smallest = w * h; target = element; }
    }
    NSMutableDictionary *payload = [@{@"element": target ?: (id)[NSNull null], @"point": @{@"x": @(x), @"y": @(y)},
        @"coordinate_space": @"points", @"resolution": @"smallest_containing_rect", @"occlusion_verified": @NO} mutableCopy];
    if ([p[@"debug"] boolValue]) payload[@"debug"] = [session diagnostics];
    return ODAXJSON(payload, ODCodeOK);
}
static ODResult *ODAXTap(NSDictionary *p, ODRequest *request, ODAXSession *session, ODAXTapHandler tap) {
    NSString *error = nil; NSArray *all = ODAXQuery(session, request, &error);
    if (!all) return ODAXQueryError(error, request);
    NSArray *matches = ODAXMatchingElements(all, p); NSInteger index = [p[@"index"] integerValue];
    if (!matches.count) return ODAXJSON(@{@"tapped": @NO, @"reason": @"no_match", @"query": @{@"text": p[@"identifier"] ?: p[@"text"] ?: @"", @"role": p[@"role"] ?: @"", @"exact": @([p[@"identifier"] length] || [p[@"match"] isEqual:@"exact"])}}, ODCodeNotFound);
    if (index < 0 || index >= (NSInteger)matches.count) return ODAXJSON(@{@"tapped": @NO, @"reason": @"index_out_of_range", @"matched_count": @(matches.count), @"index": @(index)}, ODCodeInvalidArgument);
    NSDictionary *element = matches[(NSUInteger)index], *point = element[@"tap_point"];
    if (!point) return ODAXJSON(@{@"tapped": @NO, @"reason": @"no_tap_point", @"element": ODAXElementSummary(element)}, ODCodeFailed);
    if (request.isCancelled) return ODAXCancelled();
    if (!tap || !tap([point[@"x"] doubleValue], [point[@"y"] doubleValue], &error)) return ODAXJSON(@{@"tapped": @NO, @"reason": @"tap_failed", @"error": error ?: @"tap failed", @"element": ODAXElementSummary(element)}, ODCodeFailed);
    return ODAXJSON(@{@"tapped": @YES, @"matched_count": @(matches.count), @"index": @(index), @"point": point, @"element": ODAXElementSummary(element)}, ODCodeOK);
}
static ODResult *ODAXWait(BOOL appear, NSDictionary *p, ODRequest *request, ODAXSession *session) {
    double timeoutMs = p[@"timeout_ms"] ? [p[@"timeout_ms"] doubleValue] : 5000;
    double interval = p[@"interval_ms"] ? [p[@"interval_ms"] doubleValue] : 500;
    if (timeoutMs <= 0) timeoutMs = 5000; timeoutMs = MIN(timeoutMs, 30000); interval = MAX(interval, 100);
    double maxInterval = MAX(interval, 1000), start = ODAXNow(), deadline = start + timeoutMs / 1000;
    // 外层路由超时会取消 request；轮询睡眠以 20ms 分段检查，不占主线程。
    for (;;) {
        if (request.isCancelled) return ODAXCancelled();
        NSString *error = nil; NSArray *all = ODAXQuery(session, request, &error);
        if (!all) return ODAXQueryError(error, request); // AX失败/截断绝不作为“消失”
        if (request.isCancelled) return ODAXCancelled();
        NSArray *matches = ODAXMatchingElements(all, p); double now = ODAXNow();
        if (now <= deadline && (appear ? matches.count > 0 : matches.count == 0)) {
            NSMutableDictionary *payload = [@{appear ? @"found" : @"disappeared": @YES, @"waited_ms": @((NSInteger)((now - start) * 1000))} mutableCopy];
            if (appear) { payload[@"matched_count"] = @(matches.count); payload[@"element"] = ODAXElementSummary(matches.firstObject); }
            return ODAXJSON(payload, ODCodeOK);
        }
        if (now >= deadline) break;
        double next = MIN(deadline, now + interval / 1000);
        while (ODAXNow() < next) { if (request.isCancelled) return ODAXCancelled(); usleep((useconds_t)(MIN(0.02, MAX(0, next - ODAXNow())) * 1000000)); }
        if (ODAXNow() >= deadline) break;
        interval = MIN(interval * 2, maxInterval);
    }
    return ODAXJSON(@{appear ? @"found" : @"disappeared": @NO, @"waited_ms": @((NSInteger)((ODAXNow() - start) * 1000))}, ODCodeTimeout);
}
ODResult *ODAXExecuteTool(NSString *name, NSDictionary *params, ODRequest *request, ODAXSession *session, ODAXTapHandler tap) {
    if (![@[@"tap_element", @"wait_for_element", @"wait_for_disappear", @"get_ui_elements", @"get_element_at_point"] containsObject:name]) return [ODResult unsupported:@"Unknown AX tool"];
    NSString *error = nil;
    if (!ODAXValidate(name, params, &error)) return [ODResult error:ODCodeInvalidArgument message:error];
    if (request.isCancelled) return ODAXCancelled();
    if (![session acquire:&error]) return ODAXQueryError(error, request);
    @try {
        if (request.isCancelled) return ODAXCancelled();
        if ([name isEqual:@"get_ui_elements"]) return ODAXList(params, request, session);
        if ([name isEqual:@"get_element_at_point"]) return ODAXAtPoint(params, request, session);
        if ([name isEqual:@"tap_element"]) return ODAXTap(params, request, session, tap);
        return ODAXWait([name isEqual:@"wait_for_element"], params, request, session);
    } @catch (NSException *exception) {
        return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:@"AX exception: %@", exception.reason ?: exception.name]];
    } @finally { [session releaseLease]; }
}
