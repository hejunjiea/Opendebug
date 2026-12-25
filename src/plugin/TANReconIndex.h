//
//  TANReconIndex.h
//  ODebug
//
//  复刻索引：把原版 class-dump 头文件与 selector 映射表编成的 JSON 读进设备，
//  让 !idx 能按 类/selector 查原版声明签名、原版 RVA 和“是否已经复刻”，
//  并把运行时签名与声明签名直接比对。配合 !hook 只读 trace 使用：
//  先查是否已复刻 → 再核对 ABI → 最后才挂 trace，避免重复复刻和无谓试错。
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

/// 处理 `!idx ...` 命令；返回要回给控制台的文本。
FOUNDATION_EXPORT NSString *TANIdxHandleCommand(NSString *raw);

/// 已加载索引时返回统计摘要，未加载返回 nil。
FOUNDATION_EXPORT NSString * _Nullable TANIdxStatusText(void);

/// `!hook` 成功后调用：若该 selector 已有复刻实现/原版地址，返回一行提示；否则 nil。
FOUNDATION_EXPORT NSString * _Nullable TANIdxHintForSelector(NSString *className,
                                                                NSString *selector);

NS_ASSUME_NONNULL_END
