#pragma once
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
// 固定只读 profile：tojb。该接口不接受地址、selector 或任意对象表达式。
FOUNDATION_EXPORT NSString *TANWindowStateReceipt(NSString *argument);
// 内部编译API；只接受调用方已编译的采样闭包，不连接命令/地址解析器。
FOUNDATION_EXPORT NSString *TANEvidenceCaptureOnMain(
    NSString *(^capture)(BOOL (^isCancelled)(void)), NSTimeInterval timeout);

// 独立受限动作：只接受精确 tojb toggle-multiscreen；invoked仅证明入口返回。
FOUNDATION_EXPORT NSString *TANWindowActionReceipt(NSString *argument);

NS_ASSUME_NONNULL_END
