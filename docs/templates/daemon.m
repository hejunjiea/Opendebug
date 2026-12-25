// 后台管家侧功能模板：复制到 src/daemon/ODSystemInfo.m，改函数名、工具名和说明即可。
#import "ODCapability.h"

static ODResult *ODExampleDaemon(NSDictionary<NSString *, id> *params, ODRequest *req) {
    (void)params;
    (void)req;
    return [ODResult okWithMessage:@"示例后台功能已执行"];
}

OD_CAPABILITY(@"example_daemon_tool",
              OD_RISK_SYSTEM,
              @"后台侧示例功能：复制本文件后改成实际动作",
              OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}"),
              ODExampleDaemon)
