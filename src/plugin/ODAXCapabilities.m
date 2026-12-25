// 批次3：AX工具只通过共享注册表路由，保留46项MCP合同。
#import "ODCapability.h"
#import "ODAXTools.h"
#import "ODHIDManager.h"

static ODResult *ODAXRun(NSString *name, NSDictionary *params, ODRequest *request) {
    return ODAXExecuteTool(name, params, request, [ODAXSession sharedSession], ^BOOL(double x, double y, NSString **error) {
        return [[ODHIDManager sharedInstance] tapAtPoint:CGPointMake(x, y) error:error];
    });
}
static ODResult *ODCap_tap_element(NSDictionary *p, ODRequest *r) { return ODAXRun(@"tap_element", p, r); }
static ODResult *ODCap_wait_for_element(NSDictionary *p, ODRequest *r) { return ODAXRun(@"wait_for_element", p, r); }
static ODResult *ODCap_wait_for_disappear(NSDictionary *p, ODRequest *r) { return ODAXRun(@"wait_for_disappear", p, r); }
static ODResult *ODCap_get_ui_elements(NSDictionary *p, ODRequest *r) { return ODAXRun(@"get_ui_elements", p, r); }
static ODResult *ODCap_get_element_at_point(NSDictionary *p, ODRequest *r) { return ODAXRun(@"get_element_at_point", p, r); }

OD_CAPABILITY(@"tap_element", OD_RISK_CONTROL, @"按文本、标识或角色定位可见元素并点击",
    @"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"identifier\":{\"type\":\"string\"},\"role\":{\"type\":\"string\"},\"match\":{\"type\":\"string\"},\"index\":{\"type\":\"integer\"}}}", ODCap_tap_element)
OD_CAPABILITY(@"wait_for_element", OD_RISK_VIEW, @"等待可见元素出现，协作检查取消与超时",
    @"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"identifier\":{\"type\":\"string\"},\"role\":{\"type\":\"string\"},\"match\":{\"type\":\"string\"},\"timeout_ms\":{\"type\":\"number\"},\"interval_ms\":{\"type\":\"number\"}}}", ODCap_wait_for_element)
OD_CAPABILITY(@"wait_for_disappear", OD_RISK_VIEW, @"等待可见元素消失，查询失败不作为消失证据",
    @"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"identifier\":{\"type\":\"string\"},\"role\":{\"type\":\"string\"},\"match\":{\"type\":\"string\"},\"timeout_ms\":{\"type\":\"number\"},\"interval_ms\":{\"type\":\"number\"}}}", ODCap_wait_for_disappear)
OD_CAPABILITY(@"get_ui_elements", OD_RISK_VIEW, @"读取有界AX树并输出屏幕点坐标与可见范围",
    @"{\"type\":\"object\",\"properties\":{\"visible_only\":{\"type\":\"boolean\"},\"clickable_only\":{\"type\":\"boolean\"},\"limit\":{\"type\":\"integer\"},\"max_elements\":{\"type\":\"integer\"},\"debug\":{\"type\":\"boolean\"}}}", ODCap_get_ui_elements)
OD_CAPABILITY(@"get_element_at_point", OD_RISK_VIEW, @"返回坐标处最小可见矩形候选，不推断遮挡",
    @"{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"},\"debug\":{\"type\":\"boolean\"}},\"required\":[\"x\",\"y\"]}", ODCap_get_element_at_point)
