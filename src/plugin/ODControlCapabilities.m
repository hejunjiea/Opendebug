// ODControlCapabilities.m — 批次 2 硬件按键与解锁恢复
#import "ODCapability.h"
#import "ODCapabilitySupport.h"
#import "ODHIDManager.h"
#import "ODScreenManager.h"
#import <UIKit/UIKit.h>

static NSDictionary<NSString *, id> *ODControlStateJSON(ODScreenSnapshot snapshot) {
    return @{
        @"screen_on": snapshot.screenOnKnown ? @(snapshot.screenOn) : [NSNull null],
        @"screen_on_known": @(snapshot.screenOnKnown),
        @"locked": snapshot.lockedKnown ? @(snapshot.locked) : [NSNull null],
        @"locked_known": @(snapshot.lockedKnown),
        @"lock_screen_visible": snapshot.lockScreenVisibleKnown ? @(snapshot.lockScreenVisible) : [NSNull null],
        @"lock_screen_visible_known": @(snapshot.lockScreenVisibleKnown),
        @"state_conflict": @(snapshot.stateConflict),
    };
}

static ODResult *ODPressButton(ODHIDButton button, NSString *label,
                               NSDictionary<NSString *, id> *p) {
    double duration = 100;
    NSString *error = nil;
    if (!ODSupportNumber(p, @"duration", NO, 100, &duration, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"按键时长无效"];
    }
    if (duration <= 0) duration = 100;
    ODScreenSnapshot before = ODScreenSnapshotRead();
    if (![[ODHIDManager sharedInstance] pressButton:button durationMs:duration error:&error]) {
        return [ODResult error:ODCodeFailed
                       message:[NSString stringWithFormat:@"Failed to press %@: %@", label, error ?: @"未知错误"]];
    }
    if (button == ODHIDButtonHome) {
        usleep(250 * 1000);
        ODScreenSnapshot after = ODScreenSnapshotRead();
        BOOL wasLocked = before.lockedKnown && before.locked;
        BOOL wasScreenOff = before.screenOnKnown && !before.screenOn;
        if (wasLocked || wasScreenOff) {
            NSDictionary *payload = @{
                @"button": @"home",
                @"duration_ms": @(duration),
                @"before_state": ODControlStateJSON(before),
                @"after_state": ODControlStateJSON(after),
                @"verify_required": @YES,
                @"recommended_tool": @"wake_and_home",
                @"warning": @"The device was locked or the screen was off before this Home press. Verify with wake_and_home, screenshot, get_screen_info, or get_frontmost_app.",
            };
            return [ODResult okWithPayload:payload message:ODSupportJSONText(payload)];
        }
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:
        @"%@ button pressed (%.0fms)", label, duration]];
}

static ODResult *ODCap_press_volume_up(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    return ODPressButton(ODHIDButtonVolumeUp, @"volume_up", p);
}
static ODResult *ODCap_press_volume_down(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    return ODPressButton(ODHIDButtonVolumeDown, @"volume_down", p);
}
static ODResult *ODCap_press_power(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    return ODPressButton(ODHIDButtonPower, @"power", p);
}
static ODResult *ODCap_press_home(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    return ODPressButton(ODHIDButtonHome, @"home", p);
}
static ODResult *ODCap_toggle_mute(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    return ODPressButton(ODHIDButtonMute, @"mute", p);
}

static ODResult *ODCap_wake_and_home(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *sequence = ODSupportString(p, @"sequence");
    double duration = 100, delayMs = 300;
    NSString *error = nil;
    if (!ODSupportNumber(p, @"duration", NO, 100, &duration, &error) ||
        !ODSupportNumber(p, @"delay_ms", NO, 300, &delayMs, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"wake_and_home 参数无效"];
    }
    if (duration <= 0) duration = 100;
    if (delayMs < 0) delayMs = 0;
    NSString *normalized = sequence.length > 0 ? sequence.lowercaseString : @"auto";
    if (![normalized isEqualToString:@"auto"] &&
        ![normalized isEqualToString:@"power_then_home"] &&
        ![normalized isEqualToString:@"home_twice"]) {
        return [ODResult error:ODCodeInvalidArgument
                       message:@"Invalid sequence: expected auto, power_then_home, or home_twice"];
    }
    ODScreenSnapshot before = ODScreenSnapshotRead();
    NSString *used = normalized;
    if ([normalized isEqualToString:@"auto"]) {
        BOOL on = before.screenOnKnown && before.screenOn;
        used = on ? @"home_twice" : @"power_then_home";
    }
    NSMutableArray<NSString *> *steps = [NSMutableArray array];
    ODHIDManager *hid = [ODHIDManager sharedInstance];
    if ([used isEqualToString:@"power_then_home"]) {
        if (![hid pressButton:ODHIDButtonPower durationMs:duration error:&error]) {
            return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:
                @"wake_and_home failed at power: %@", error ?: @"unknown"]];
        }
        [steps addObject:@"power"];
        usleep((useconds_t)(delayMs * 1000.0));
        if (![hid pressButton:ODHIDButtonHome durationMs:duration error:&error]) {
            return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:
                @"wake_and_home failed at home: %@", error ?: @"unknown"]];
        }
        [steps addObject:@"home"];
    } else {
        for (NSInteger index = 0; index < 2; index++) {
            if (![hid pressButton:ODHIDButtonHome durationMs:duration error:&error]) {
                return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:
                    @"wake_and_home failed at home #%ld: %@", (long)(index + 1), error ?: @"unknown"]];
            }
            [steps addObject:@"home"];
            if (index == 0) usleep((useconds_t)(delayMs * 1000.0));
        }
    }
    usleep((useconds_t)(MAX(delayMs, 250.0) * 1000.0));
    ODScreenSnapshot after = ODScreenSnapshotRead();
    NSDictionary *payload = @{
        @"sequence": used,
        @"steps": steps,
        @"before_state": ODControlStateJSON(before),
        @"after_state": ODControlStateJSON(after),
        @"verify_required": @YES,
        @"next_step": @"Call screenshot, get_screen_info, or get_frontmost_app before continuing. Do not assume this reached the Home screen without verification.",
    };
    return [ODResult okWithPayload:payload message:ODSupportJSONText(payload)];
}

OD_CAPABILITY(@"press_volume_up", OD_RISK_CONTROL, @"按音量加键",
    @"{\"type\":\"object\",\"properties\":{\"duration\":{\"type\":\"number\"}}}", ODCap_press_volume_up)
OD_CAPABILITY(@"press_volume_down", OD_RISK_CONTROL, @"按音量减键",
    @"{\"type\":\"object\",\"properties\":{\"duration\":{\"type\":\"number\"}}}", ODCap_press_volume_down)
OD_CAPABILITY(@"press_power", OD_RISK_CONTROL, @"按电源键",
    @"{\"type\":\"object\",\"properties\":{\"duration\":{\"type\":\"number\"}}}", ODCap_press_power)
OD_CAPABILITY(@"press_home", OD_RISK_CONTROL, @"按 Home 键",
    @"{\"type\":\"object\",\"properties\":{\"duration\":{\"type\":\"number\"}}}", ODCap_press_home)
OD_CAPABILITY(@"toggle_mute", OD_RISK_CONTROL, @"切换静音",
    @"{\"type\":\"object\",\"properties\":{\"duration\":{\"type\":\"number\"}}}", ODCap_toggle_mute)
OD_CAPABILITY(@"wake_and_home", OD_RISK_CONTROL, @"唤醒屏幕并返回主屏幕",
    @"{\"type\":\"object\",\"properties\":{\"sequence\":{\"type\":\"string\",\"enum\":[\"auto\",\"power_then_home\",\"home_twice\"]},\"duration\":{\"type\":\"number\"},\"delay_ms\":{\"type\":\"number\"}}}", ODCap_wake_and_home)
