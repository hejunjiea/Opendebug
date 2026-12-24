#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 原项目 ios-mcp HIDManager 的 OpenDebug 前缀版本。
// 只实现 P0 单指手势，不包含 MCP HTTP、AX、OCR 或 App 管理。
@interface ODHIDManager : NSObject

+ (instancetype)sharedInstance;

- (BOOL)tapAtPoint:(CGPoint)point error:(NSString * _Nullable * _Nullable)error;
- (BOOL)swipeFromPoint:(CGPoint)from
               toPoint:(CGPoint)to
              duration:(NSTimeInterval)durationMs
                 steps:(NSInteger)steps
                 error:(NSString * _Nullable * _Nullable)error;
- (BOOL)longPressAtPoint:(CGPoint)point
                duration:(NSTimeInterval)durationMs
                   error:(NSString * _Nullable * _Nullable)error;
- (BOOL)dragFromPoint:(CGPoint)from
              toPoint:(CGPoint)to
         holdDuration:(NSTimeInterval)holdMs
         moveDuration:(NSTimeInterval)moveMs
                steps:(NSInteger)steps
                error:(NSString * _Nullable * _Nullable)error;

/// 只读自检：当前触摸屏 SenderID、是否回退到固定值、最近一次注入提交摘要。
/// 不构造事件、不调用 dispatch、不改变屏幕状态；输出中的 submitted 仅表示事件已送入 IOHID。
- (NSString *)statusText;

@end

NS_ASSUME_NONNULL_END
