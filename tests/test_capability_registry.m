#import <Foundation/Foundation.h>
#import "ODCapability.h"

static int failures = 0;

static void check(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        failures++;
    }
}

static ODResult *ODEchoHandler(NSDictionary<NSString *, id> *params, ODRequest *req) {
    (void)req;
    return [ODResult okWithPayload:params message:@"回声"];
}

static NSString *ODLegacyEcho(NSArray<NSString *> *args, ODRequest *req) {
    (void)req;
    return [args componentsJoinedByString:@" "];
}

OD_CAPABILITY(@"unit_echo",
              OD_RISK_VIEW,
              @"测试回声：把输入参数原样返回",
              OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},\"required\":[\"text\"],\"additionalProperties\":false}"),
              ODEchoHandler)

OD_CAPABILITY(@"unit_echo",
              OD_RISK_CONTROL,
              @"重复登记应当被拒绝",
              OD_SCHEMA(@"{\"type\":\"object\"}"),
              ODEchoHandler)

OD_CAPABILITY(@"unit_bad_schema",
              OD_RISK_VIEW,
              @"参数结构非法",
              @"{not json",
              ODEchoHandler)

OD_CAPABILITY(@"unit_bad_shape",
              OD_RISK_VIEW,
              @"参数结构根类型不是对象",
              OD_SCHEMA(@"{\"type\":\"array\"}"),
              ODEchoHandler)

OD_CAPABILITY(@"unit_empty_summary",
              OD_RISK_CONTROL,
              @"   ",
              OD_SCHEMA(@"{\"type\":\"object\"}"),
              ODEchoHandler)

OD_CAPABILITY(@"unit_nil_handler",
              OD_RISK_VIEW,
              @"处理函数为空",
              OD_SCHEMA(@"{\"type\":\"object\"}"),
              (ODCapabilityHandler)NULL)

OD_CAPABILITY(@"unit_bad_risk",
              (ODRisk)99,
              @"权限类别越界",
              OD_SCHEMA(@"{\"type\":\"object\"}"),
              ODEchoHandler)

OD_LEGACY(@"!unitecho", ODLegacyEcho)
OD_LEGACY(@"!unitecho", ODLegacyEcho)

int main(void) {
    @autoreleasepool {
        NSArray<ODCapabilityDescriptor *> *capabilities = [ODCapabilityRegistry capabilities];
        check(capabilities.count == 1, @"重复/非法登记不应进入能力表");
        check([[capabilities.firstObject name] isEqualToString:@"unit_echo"], @"首个合法登记应保留");
        check([ODCapabilityRegistry capabilityNamed:@"unit_echo"] != nil, @"按名查询应命中");
        check([ODCapabilityRegistry capabilityNamed:@"unit_bad_schema"] == nil, @"非法参数结构不应登记");
        check([ODCapabilityRegistry capabilityNamed:@"unit_bad_shape"] == nil, @"根类型非对象不应登记");
        check([ODCapabilityRegistry capabilityNamed:@"unit_bad_risk"] == nil, @"越界权限不应登记");

        NSArray<ODLegacyDescriptor *> *legacy = [ODCapabilityRegistry legacyCommands];
        check(legacy.count == 1, @"重复旧命令只保留一个");
        check([[legacy.firstObject command] isEqualToString:@"!unitecho"], @"旧命令名应保持");
        check([ODCapabilityRegistry legacyCommandNamed:@"!unitecho"].parser != NULL, @"旧命令解析函数可查到");

        NSArray<NSDictionary<NSString *, id> *> *errors = [ODCapabilityRegistry registrationErrors];
        NSMutableArray<NSString *> *messages = [NSMutableArray array];
        for (NSDictionary<NSString *, id> *error in errors) {
            [messages addObject:[NSString stringWithFormat:@"%@:%@:%@",
                                 error[@"kind"], error[@"name"], error[@"message"]]];
        }
        NSString *joined = [messages componentsJoinedByString:@"\n"];
        check(errors.count == 7, @"应恰好记录 7 条登记错误");
        check([joined containsString:@"工具名重复"], @"应报告工具名重复");
        check([joined containsString:@"参数结构不是合法 JSON"], @"应报告参数结构非法");
        check([joined containsString:@"参数结构根类型必须是 object"], @"应报告根类型非法");
        check([joined containsString:@"中文说明为空"], @"应报告说明为空");
        check([joined containsString:@"处理函数为空"], @"应报告处理函数为空");
        check([joined containsString:@"权限类别越界"], @"应报告权限越界");
        check([joined containsString:@"旧命令重复"], @"应报告旧命令重复");

        NSArray<NSDictionary<NSString *, id> *> *json = [ODCapabilityRegistry capabilitiesJSON];
        check(json.count == 1, @"能力 JSON 数量应与能力表一致");
        check([json.firstObject[@"risk"] isEqualToString:@"view"], @"权限应序列化为 view");
        check([json.firstObject[@"name"] isEqualToString:@"unit_echo"], @"能力 JSON 应含名称");
        check([json.firstObject[@"schema"] isKindOfClass:[NSDictionary class]], @"能力 JSON 应含解析后的结构");

        NSString *error = nil;
        BOOL valid = [ODCapabilityRegistry validateParams:@{@"text": @"你好"}
                                      forCapabilityNamed:@"unit_echo"
                                                   error:&error];
        check(valid && error == nil, @"合法参数应通过校验");

        error = nil;
        valid = [ODCapabilityRegistry validateParams:@{}
                              forCapabilityNamed:@"unit_echo"
                                           error:&error];
        check(!valid && [error containsString:@"缺少必填参数 text"], @"缺少必填参数应失败");

        error = nil;
        valid = [ODCapabilityRegistry validateParams:@{@"text": @42}
                              forCapabilityNamed:@"unit_echo"
                                           error:&error];
        check(!valid && [error containsString:@"类型不符合要求"], @"类型不符应失败");

        error = nil;
        valid = [ODCapabilityRegistry validateParams:@{@"text": @"你好", @"extra": @1}
                              forCapabilityNamed:@"unit_echo"
                                           error:&error];
        check(!valid && [error containsString:@"未知参数 extra"], @"additionalProperties=false 应拒绝未知参数");

        error = nil;
        valid = [ODCapabilityRegistry validateParams:(NSDictionary *)@[@"not", @"object"]
                              forCapabilityNamed:@"unit_echo"
                                           error:&error];
        check(!valid && [error containsString:@"参数必须是对象"], @"非对象参数应失败");

        NSDictionary<NSString *, id> *nestedSchema = @{
            @"type": @"object",
            @"properties": @{
                @"items": @{
                    @"type": @"array",
                    @"items": @{@"type": @"object",
                                @"properties": @{@"enabled": @{@"type": @"boolean"}},
                                @"required": @[@"enabled"],
                                @"additionalProperties": @NO},
                },
            },
            @"required": @[@"items"],
            @"additionalProperties": @NO,
        };
        error = nil;
        check([ODCapabilityRegistry validateParams:@{@"items": @[@{@"enabled": @YES}]}
                                    againstSchema:nestedSchema
                                            error:&error], @"嵌套对象/数组合法参数应通过");
        error = nil;
        valid = [ODCapabilityRegistry validateParams:@{@"items": @[@{@"enabled": @"yes"}]}
                                   againstSchema:nestedSchema
                                           error:&error];
        check(!valid && [error containsString:@"items[0].enabled"], @"嵌套类型错误应指出路径");

        ODResult *ok = [ODResult okWithMessage:@"完成"];
        check(ok.isSuccess && ok.status == ODResultStatusOK, @"OK 结果状态正确");
        ODResult *unsupported = [ODResult unsupported:@"不支持"];
        check(unsupported.status == ODResultStatusUnsupported, @"unsupported 状态正确");
        ODResult *unknown = [ODResult unknown:@"未知"];
        check(unknown.status == ODResultStatusUnknown, @"unknown 状态正确");
        ODResult *failure = [ODResult error:ODCodeUnavailable message:@"设备不在线"];
        check(!failure.isSuccess && failure.code == ODCodeUnavailable, @"错误码应保留");
        NSDictionary<NSString *, id> *dict = [failure dictionaryRepresentation];
        check([dict[@"status"] isEqualToString:@"error"] && [dict[@"success"] isEqual:@NO], @"结果 JSON 字段正确");

        if (failures > 0) {
            fprintf(stderr, "能力注册表测试失败：%d 项\n", failures);
            return 1;
        }
        printf("能力注册表与参数校验测试通过\n");
    }
    return 0;
}
