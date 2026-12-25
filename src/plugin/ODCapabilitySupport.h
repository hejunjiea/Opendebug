#ifndef ODCapabilitySupport_h
#define ODCapabilitySupport_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

static inline BOOL ODSupportNumber(NSDictionary<NSString *, id> *params,
                                   NSString *key, BOOL required, double defaultVal,
                                   double *value, NSString * _Nullable * _Nullable error) {
    id raw = params[key];
    if (raw == nil) {
        if (required) {
            if (error) *error = [NSString stringWithFormat:@"缺少参数：%@", key];
            return NO;
        }
        *value = defaultVal;
        return YES;
    }
    if (![raw isKindOfClass:[NSNumber class]] ||
        CFGetTypeID((__bridge CFTypeRef)raw) == CFBooleanGetTypeID()) {
        if (error) *error = [NSString stringWithFormat:@"参数 %@ 必须是数字", key];
        return NO;
    }
    *value = [(NSNumber *)raw doubleValue];
    return YES;
}

static inline BOOL ODSupportInteger(NSDictionary<NSString *, id> *params,
                                    NSString *key, BOOL required, NSInteger defaultVal,
                                    NSInteger *value, NSString * _Nullable * _Nullable error) {
    double number = 0;
    if (!ODSupportNumber(params, key, required, (double)defaultVal, &number, error)) return NO;
    *value = (NSInteger)llround(number);
    return YES;
}

static inline NSString *ODSupportString(NSDictionary<NSString *, id> *params, NSString *key) {
    id raw = params[key];
    return [raw isKindOfClass:[NSString class]] ? (NSString *)raw : nil;
}

static inline BOOL ODSupportBool(NSDictionary<NSString *, id> *params,
                                 NSString *key, BOOL defaultVal, BOOL *value,
                                 NSString * _Nullable * _Nullable error) {
    id raw = params[key];
    if (raw == nil) {
        *value = defaultVal;
        return YES;
    }
    if (![raw isKindOfClass:[NSNumber class]]) {
        if (error) *error = [NSString stringWithFormat:@"参数 %@ 必须是布尔值", key];
        return NO;
    }
    *value = [(NSNumber *)raw boolValue];
    return YES;
}

static inline NSString *ODSupportJSONText(id object) {
    if (![NSJSONSerialization isValidJSONObject:object]) return @"{}";
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:&error];
    if (data == nil) return @"{}";
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"{}";
}

NS_ASSUME_NONNULL_END

#endif /* ODCapabilitySupport_h */
