/**
 * TANFunctionTrace - 模块内 C 函数入口/返回探针
 *
 * 所有地址必须以模块 + 架构 + UUID + SHA-256 + image-relative offset
 * 共同校验。该模块只提供 log-only 观察，不改变原函数参数或返回值。
 */
#ifndef TANFunctionTrace_h
#define TANFunctionTrace_h

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 处理 `!re ctrace ...` 的参数文本；返回给控制台的纯文本响应。
FOUNDATION_EXPORT NSString *TANFunctionTraceHandleCommandText(NSString *rest);

#ifdef __cplusplus
}
#endif

#endif /* TANFunctionTrace_h */
