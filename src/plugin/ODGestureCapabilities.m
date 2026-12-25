// ODGestureCapabilities.m — 批次 2 手势能力（MCP 版参数）
#import "ODCapability.h"
#import "ODCapabilitySupport.h"
#import "ODHIDManager.h"
#import <UIKit/UIKit.h>

static ODResult *ODGestureFailure(NSString *prefix, NSString *error) {
    return [ODResult error:ODCodeFailed
                   message:[NSString stringWithFormat:@"%@: %@", prefix, error ?: @"未知错误"]];
}

static ODResult *ODCap_swipe_screen(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    double fromX = 0, fromY = 0, toX = 0, toY = 0, duration = 300;
    NSInteger steps = 20;
    NSString *error = nil;
    if (!ODSupportNumber(p, @"fromX", YES, 0, &fromX, &error) ||
        !ODSupportNumber(p, @"fromY", YES, 0, &fromY, &error) ||
        !ODSupportNumber(p, @"toX", YES, 0, &toX, &error) ||
        !ODSupportNumber(p, @"toY", YES, 0, &toY, &error) ||
        !ODSupportNumber(p, @"duration", NO, 300, &duration, &error) ||
        !ODSupportInteger(p, @"steps", NO, 20, &steps, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"手势参数无效"];
    }
    CGPoint from = CGPointMake(fromX, fromY);
    CGPoint to = CGPointMake(toX, toY);
    if (![[ODHIDManager sharedInstance] swipeFromPoint:from toPoint:to
                                             duration:duration steps:steps error:&error]) {
        return ODGestureFailure(@"Swipe failed", error);
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:
        @"Swiped from (%.1f, %.1f) to (%.1f, %.1f), duration %.0fms, steps %ld",
        from.x, from.y, to.x, to.y, duration, (long)steps]];
}

static ODResult *ODCap_long_press(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    double x = 0, y = 0, duration = 500;
    NSString *error = nil;
    if (!ODSupportNumber(p, @"x", YES, 0, &x, &error) ||
        !ODSupportNumber(p, @"y", YES, 0, &y, &error) ||
        !ODSupportNumber(p, @"duration", NO, 500, &duration, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"长按参数无效"];
    }
    CGPoint point = CGPointMake(x, y);
    if (![[ODHIDManager sharedInstance] longPressAtPoint:point duration:duration error:&error]) {
        return ODGestureFailure(@"Long press failed", error);
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:
        @"Long pressed at (%.1f, %.1f) for %.0fms", point.x, point.y, duration]];
}

static BOOL ODPointFromValue(id raw, NSValue **out, NSString **error) {
    if (![raw isKindOfClass:[NSDictionary class]]) {
        if (error) *error = @"points 的每一项必须是 {x,y} 对象";
        return NO;
    }
    NSDictionary *pointDict = (NSDictionary *)raw;
    double x = 0, y = 0;
    if (!ODSupportNumber(pointDict, @"x", YES, 0, &x, error) ||
        !ODSupportNumber(pointDict, @"y", YES, 0, &y, error)) return NO;
    *out = [NSValue valueWithCGPoint:CGPointMake(x, y)];
    return YES;
}

static ODResult *ODCap_drag_and_drop(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *error = nil;
    NSMutableArray<NSValue *> *points = [NSMutableArray array];
    id rawPoints = p[@"points"];
    if (rawPoints != nil) {
        if (![rawPoints isKindOfClass:[NSArray class]]) {
            return [ODResult error:ODCodeInvalidArgument message:@"points 必须是数组"];
        }
        for (id raw in (NSArray *)rawPoints) {
            NSValue *value = nil;
            if (!ODPointFromValue(raw, &value, &error)) {
                return [ODResult error:ODCodeInvalidArgument message:error ?: @"points 参数无效"];
            }
            [points addObject:value];
        }
        if (points.count < 2) {
            return [ODResult error:ODCodeInvalidArgument message:@"points 至少需要两个点"];
        }
    } else {
        double fromX = 0, fromY = 0, toX = 0, toY = 0;
        if (!ODSupportNumber(p, @"fromX", YES, 0, &fromX, &error) ||
            !ODSupportNumber(p, @"fromY", YES, 0, &fromY, &error) ||
            !ODSupportNumber(p, @"toX", YES, 0, &toX, &error) ||
            !ODSupportNumber(p, @"toY", YES, 0, &toY, &error)) {
            return [ODResult error:ODCodeInvalidArgument
                           message:error ?: @"拖拽需要 points 或 fromX/fromY/toX/toY"];
        }
        [points addObject:[NSValue valueWithCGPoint:CGPointMake(fromX, fromY)]];
        [points addObject:[NSValue valueWithCGPoint:CGPointMake(toX, toY)]];
    }
    double holdMs = 500, moveMs = 300;
    NSInteger steps = 20;
    if (!ODSupportNumber(p, @"hold_duration", NO, 500, &holdMs, &error) ||
        !ODSupportNumber(p, @"move_duration", NO, 300, &moveMs, &error) ||
        !ODSupportInteger(p, @"steps", NO, 20, &steps, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"拖拽参数无效"];
    }
    if (![[ODHIDManager sharedInstance] dragAlongPoints:points
                                           holdDuration:holdMs
                                           moveDuration:moveMs
                                                  steps:steps
                                                  error:&error]) {
        return ODGestureFailure(@"Drag and drop failed", error);
    }
    CGPoint from = points.firstObject.CGPointValue;
    CGPoint to = points.lastObject.CGPointValue;
    return [ODResult okWithMessage:[NSString stringWithFormat:
        @"Dragged along %lu points from (%.1f, %.1f) to (%.1f, %.1f), hold %.0fms, move %.0fms",
        (unsigned long)points.count, from.x, from.y, to.x, to.y, holdMs, moveMs]];
}

static ODResult *ODCap_double_tap(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    double x = 0, y = 0, interval = 100;
    NSString *error = nil;
    if (!ODSupportNumber(p, @"x", YES, 0, &x, &error) ||
        !ODSupportNumber(p, @"y", YES, 0, &y, &error) ||
        !ODSupportNumber(p, @"interval", NO, 100, &interval, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"双击参数无效"];
    }
    CGPoint point = CGPointMake(x, y);
    if (![[ODHIDManager sharedInstance] doubleTapAtPoint:point intervalMs:interval error:&error]) {
        return ODGestureFailure(@"Double tap failed", error);
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:
        @"Double tapped at (%.1f, %.1f) with %.0fms interval", point.x, point.y, interval]];
}

OD_CAPABILITY(@"swipe_screen", OD_RISK_CONTROL, @"按起止坐标滑动屏幕",
    @"{\"type\":\"object\",\"properties\":{\"fromX\":{\"type\":\"number\"},\"fromY\":{\"type\":\"number\"},\"toX\":{\"type\":\"number\"},\"toY\":{\"type\":\"number\"},\"duration\":{\"type\":\"number\"},\"steps\":{\"type\":\"integer\"}},\"required\":[\"fromX\",\"fromY\",\"toX\",\"toY\"]}", ODCap_swipe_screen)
OD_CAPABILITY(@"long_press", OD_RISK_CONTROL, @"在指定坐标长按指定时长",
    @"{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"},\"duration\":{\"type\":\"number\"}},\"required\":[\"x\",\"y\"]}", ODCap_long_press)
OD_CAPABILITY(@"drag_and_drop", OD_RISK_CONTROL, @"按路径拖拽并释放",
    @"{\"type\":\"object\",\"properties\":{\"points\":{\"type\":\"array\",\"items\":{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"}},\"required\":[\"x\",\"y\"]}},\"fromX\":{\"type\":\"number\"},\"fromY\":{\"type\":\"number\"},\"toX\":{\"type\":\"number\"},\"toY\":{\"type\":\"number\"},\"hold_duration\":{\"type\":\"number\"},\"move_duration\":{\"type\":\"number\"},\"steps\":{\"type\":\"integer\"}}}", ODCap_drag_and_drop)
OD_CAPABILITY(@"double_tap", OD_RISK_CONTROL, @"在同一坐标双击",
    @"{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"},\"interval\":{\"type\":\"number\"}},\"required\":[\"x\",\"y\"]}", ODCap_double_tap)
