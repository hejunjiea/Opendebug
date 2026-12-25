// ODInputCapabilities.m — 批次 2 文本与特殊按键
#import "ODCapability.h"
#import "ODCapabilitySupport.h"
#import "ODHIDManager.h"

static ODResult *ODCap_input_text(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *text = ODSupportString(p, @"text");
    if (text.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"Empty text"];
    NSString *error = nil;
    if (![[ODHIDManager sharedInstance] sendText:text chunkSize:64 delayMs:0 error:&error]) {
        return [ODResult error:ODCodeFailed
                       message:[NSString stringWithFormat:@"Input failed: %@", error ?: @"unknown"]];
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:@"Input %lu characters",
                                     (unsigned long)text.length]];
}

static ODResult *ODCap_type_text(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *text = ODSupportString(p, @"text");
    if (text.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"Empty text"];
    double delayMs = 50;
    NSString *error = nil;
    if (!ODSupportNumber(p, @"delay_ms", NO, 50, &delayMs, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"delay_ms 参数无效"];
    }
    if (delayMs < 0) delayMs = 0;
    if (![[ODHIDManager sharedInstance] sendText:text chunkSize:1 delayMs:delayMs error:&error]) {
        return [ODResult error:ODCodeFailed
                       message:[NSString stringWithFormat:@"Type failed: %@", error ?: @"unknown"]];
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:@"Typed %lu characters",
                                     (unsigned long)text.length]];
}

static ODResult *ODCap_press_key(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *key = ODSupportString(p, @"key");
    if (key.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"缺少 key 参数"];
    NSString *error = nil;
    if (![[ODHIDManager sharedInstance] pressKey:key error:&error]) {
        return [ODResult error:ODCodeFailed
                       message:[NSString stringWithFormat:@"Key press failed: %@", error ?: @"unknown"]];
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:@"Pressed key: %@", key]];
}

OD_CAPABILITY(@"input_text", OD_RISK_CONTROL, @"向当前焦点输入文本",
    @"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},\"required\":[\"text\"]}", ODCap_input_text)
OD_CAPABILITY(@"type_text", OD_RISK_CONTROL, @"逐字输入文本",
    @"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"delay_ms\":{\"type\":\"number\"}},\"required\":[\"text\"]}", ODCap_type_text)
OD_CAPABILITY(@"press_key", OD_RISK_CONTROL, @"发送特殊按键",
    @"{\"type\":\"object\",\"properties\":{\"key\":{\"type\":\"string\"}},\"required\":[\"key\"]}", ODCap_press_key)
