#import <Foundation/Foundation.h>
#import "ODCapabilitySupport.h"

static void expect(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

int main(void) {
    @autoreleasepool {
        NSString *error = nil;
        double number = 0;
        expect(!ODSupportNumber(@{}, @"x", YES, 0, &number, &error), @"required number missing");
        expect([error containsString:@"x"], @"missing number names key");
        expect(ODSupportNumber(@{}, @"x", NO, 7, &number, &error) && number == 7, @"optional number default");
        expect(ODSupportNumber(@{@"x": @12.5}, @"x", YES, 0, &number, &error) && number == 12.5, @"number accepted");
        expect(!ODSupportNumber(@{@"x": @"12"}, @"x", YES, 0, &number, &error), @"string rejected as number");
        expect(!ODSupportNumber(@{@"x": @YES}, @"x", YES, 0, &number, &error), @"boolean rejected as number");

        NSInteger integer = 0;
        expect(ODSupportInteger(@{@"n": @2.6}, @"n", YES, 0, &integer, &error) && integer == 3, @"integer rounds");

        expect([ODSupportString(@{@"s": @"abc"}, @"s") isEqualToString:@"abc"], @"string accepted");
        expect(ODSupportString(@{@"s": @1}, @"s") == nil, @"non-string rejected");

        BOOL flag = NO;
        expect(ODSupportBool(@{}, @"b", YES, &flag, &error) && flag, @"bool default");
        expect(ODSupportBool(@{@"b": @NO}, @"b", YES, &flag, &error) && !flag, @"bool accepted");
        expect(!ODSupportBool(@{@"b": @"NO"}, @"b", YES, &flag, &error), @"non-bool rejected");

        NSData *jsonData = [ODSupportJSONText(@{@"ok": @1}) dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
        expect([json[@"ok"] isEqual:@1], @"JSON output");
        expect([ODSupportJSONText(@"not an object") isEqualToString:@"{}"], @"invalid JSON fallback");
    }
    fprintf(stdout, "capability support tests passed\n");
    return 0;
}
