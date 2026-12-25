#import "ODPreferences.h"

#import <math.h>

NSString * const ODPreferencesDomain = @"com.tanyou.opendebug.settings";
NSString * const ODPreferencesMCPServiceEnabledKey = @"mcpEnabled";
NSString * const ODPreferencesMCPServicePortKey = @"mcpPort";
NSString * const ODPreferencesAuthTokenKey = @"debugAuthToken";
NSString * const ODPreferencesBindAllKey = @"debugBindAll";

const uint16_t ODPreferencesDefaultMCPServicePort = 8090;
const uint16_t ODPreferencesMinimumMCPServicePort = 1024;
const uint16_t ODPreferencesMaximumMCPServicePort = 65535;

BOOL ODPreferencesPortIsValid(NSInteger port) {
    return port >= (NSInteger)ODPreferencesMinimumMCPServicePort &&
           port <= (NSInteger)ODPreferencesMaximumMCPServicePort;
}

static BOOL ODPreferencesBoolValue(id value, BOOL fallback) {
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value boolValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
        if ([text isEqualToString:@"1"] || [text isEqualToString:@"true"] ||
            [text isEqualToString:@"yes"] || [text isEqualToString:@"on"]) {
            return YES;
        }
        if ([text isEqualToString:@"0"] || [text isEqualToString:@"false"] ||
            [text isEqualToString:@"no"] || [text isEqualToString:@"off"]) {
            return NO;
        }
    }
    return fallback;
}

BOOL ODPreferencesMCPServiceEnabled(NSDictionary<NSString *, id> *preferences) {
    if (![preferences isKindOfClass:[NSDictionary class]]) return YES;
    id value = preferences[ODPreferencesMCPServiceEnabledKey];
    if (value == nil) return YES;
    return ODPreferencesBoolValue(value, YES);
}

uint16_t ODPreferencesMCPServicePort(NSDictionary<NSString *, id> *preferences,
                                     BOOL *invalidValue) {
    if (invalidValue) *invalidValue = NO;
    id value = [preferences isKindOfClass:[NSDictionary class]] ? preferences[ODPreferencesMCPServicePortKey] : nil;
    if (value == nil) return ODPreferencesDefaultMCPServicePort;

    BOOL valid = NO;
    long long parsed = 0;
    if ([value isKindOfClass:[NSNumber class]]) {
        double raw = [(NSNumber *)value doubleValue];
        if (isfinite(raw) && floor(raw) == raw && raw >= 0 && raw <= 65535.0) {
            parsed = (long long)raw;
            valid = YES;
        }
    } else if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
        if (text.length > 0 && text.length <= 5 && [text rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
            parsed = [text longLongValue];
            valid = YES;
        }
    }
    if (!valid || !ODPreferencesPortIsValid((NSInteger)parsed)) {
        if (invalidValue) *invalidValue = YES;
        return ODPreferencesDefaultMCPServicePort;
    }
    return (uint16_t)parsed;
}
