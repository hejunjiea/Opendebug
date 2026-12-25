// 插件侧功能模板：复制到 src/plugin/ODPinch.m，改函数名、工具名和说明即可。
#import "ODCapability.h"

static ODResult *ODExamplePlugin(NSDictionary<NSString *, id> *params, ODRequest *req) {
    (void)params;
    (void)req;
    return [ODResult okWithMessage:@"示例插件功能已执行"];
}

OD_CAPABILITY(@"example_plugin_tool",
              OD_RISK_VIEW,
              @"插件侧示例功能：复制本文件后改成实际动作",
              OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}"),
              ODExamplePlugin)
