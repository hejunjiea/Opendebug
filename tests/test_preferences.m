#import <Foundation/Foundation.h>
#import "ODPreferences.h"

static int gFailures = 0;

static void ODCheck(BOOL condition, NSString *what) {
    if (!condition) {
        gFailures++;
        fprintf(stderr, "FAIL: %s\n", what.UTF8String);
    }
}

static uint16_t Port(id value, BOOL *invalid) {
    NSDictionary *preferences = value ? @{ODPreferencesMCPServicePortKey: value} : @{};
    return ODPreferencesMCPServicePort(preferences, invalid);
}

int main(void) {
    @autoreleasepool {
        ODCheck([ODPreferencesDomain isEqualToString:@"com.tanyou.opendebug.settings"], @"domain");
        ODCheck([ODPreferencesMCPServiceEnabledKey isEqualToString:@"mcpEnabled"], @"enabled key");
        ODCheck([ODPreferencesMCPServicePortKey isEqualToString:@"mcpPort"], @"port key");
        ODCheck([ODPreferencesAuthTokenKey isEqualToString:@"debugAuthToken"], @"token key unchanged");
        ODCheck([ODPreferencesBindAllKey isEqualToString:@"debugBindAll"], @"bind key unchanged");
        ODCheck(ODPreferencesDefaultMCPServicePort == 8090, @"default port 8090");
        ODCheck(ODPreferencesMinimumMCPServicePort == 1024, @"min port 1024");
        ODCheck(ODPreferencesMaximumMCPServicePort == 65535, @"max port 65535");

        // 开关：缺失/未知默认开启，保持升级前行为。
        ODCheck(ODPreferencesMCPServiceEnabled(nil) == YES, @"nil prefs -> enabled");
        ODCheck(ODPreferencesMCPServiceEnabled(@{}) == YES, @"empty prefs -> enabled");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @NO}) == NO, @"number NO");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @YES}) == YES, @"number YES");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @0}) == NO, @"number 0");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @"false"}) == NO, @"string false");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @" OFF "}) == NO, @"string off");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @"true"}) == YES, @"string true");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @"1"}) == YES, @"string 1");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @"maybe"}) == YES, @"unknown string -> default");
        ODCheck(ODPreferencesMCPServiceEnabled(@{@"mcpEnabled": @[]}) == YES, @"wrong type -> default");

        // 端口：缺失回落默认且不标记非法。
        BOOL invalid = YES;
        ODCheck(ODPreferencesMCPServicePort(nil, &invalid) == 8090 && !invalid, @"nil prefs port");
        invalid = YES;
        ODCheck(ODPreferencesMCPServicePort(@{}, &invalid) == 8090 && !invalid, @"missing port");
        invalid = YES;
        ODCheck(Port(@8090, &invalid) == 8090 && !invalid, @"number 8090");
        invalid = YES;
        ODCheck(Port(@1024, &invalid) == 1024 && !invalid, @"number 1024");
        invalid = YES;
        ODCheck(Port(@65535, &invalid) == 65535 && !invalid, @"number 65535");
        invalid = YES;
        ODCheck(Port(@"  8090 ", &invalid) == 8090 && !invalid, @"padded string");
        invalid = YES;
        ODCheck(Port(@"1024", &invalid) == 1024 && !invalid, @"string 1024");
        invalid = YES;
        ODCheck(Port(@"65535", &invalid) == 65535 && !invalid, @"string 65535");

        NSArray *bad = @[@1, @1023, @65536, @0, @(-5), @8090.5, @YES, @1e20, @"",
                         @"abc", @"80a90", @"+8090", @"-1", @"8090x", @"65536", @{},
                         @[@8090]];
        for (id value in bad) {
            invalid = NO;
            uint16_t port = Port(value, &invalid);
            ODCheck(port == 8090 && invalid, [NSString stringWithFormat:@"bad port %@", value]);
        }
        ODCheck(Port(@"bad", NULL) == 8090, @"NULL invalid pointer allowed");

        ODCheck(ODPreferencesPortIsValid(1024), @"valid 1024");
        ODCheck(ODPreferencesPortIsValid(65535), @"valid 65535");
        ODCheck(!ODPreferencesPortIsValid(1023), @"invalid 1023");
        ODCheck(!ODPreferencesPortIsValid(65536), @"invalid 65536");
        ODCheck(!ODPreferencesPortIsValid(-1), @"invalid -1");
        ODCheck(!ODPreferencesPortIsValid(0), @"invalid 0");

        if (gFailures > 0) {
            fprintf(stderr, "PREFERENCES_FAILED %d\n", gFailures);
            return 1;
        }
        printf("PREFERENCES_OK\n");
    }
    return 0;
}
