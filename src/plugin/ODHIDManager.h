#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 原项目 ios-mcp HIDManager 的 OpenDebug 前缀版本。
// 只实现 P0 单指手势，不包含 MCP HTTP、AX、OCR 或 App 管理。
typedef NS_ENUM(NSInteger, ODHIDButton) {
    ODHIDButtonVolumeUp = 0,
    ODHIDButtonVolumeDown,
    ODHIDButtonPower,
    ODHIDButtonHome,
    ODHIDButtonMute,
};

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
- (BOOL)dragAlongPoints:(NSArray<NSValue *> *)points
           holdDuration:(NSTimeInterval)holdMs
           moveDuration:(NSTimeInterval)moveMs
                  steps:(NSInteger)steps
                  error:(NSString * _Nullable * _Nullable)error;
- (BOOL)doubleTapAtPoint:(CGPoint)point
              intervalMs:(NSTimeInterval)intervalMs
                   error:(NSString * _Nullable * _Nullable)error;

/// 系统/硬件按键（Consumer HID page）。按键注入不套用触摸的锁屏拒绝。
- (BOOL)pressButton:(ODHIDButton)button
          durationMs:(NSTimeInterval)durationMs
               error:(NSString * _Nullable * _Nullable)error;
/// chunkSize=0 表示按自然字符分段；type_text 使用 1，input_text 使用 64。
- (BOOL)sendText:(NSString *)text
       chunkSize:(NSUInteger)chunkSize
         delayMs:(NSTimeInterval)delayMs
           error:(NSString * _Nullable * _Nullable)error;
- (BOOL)pressKey:(NSString *)keyName
           error:(NSString * _Nullable * _Nullable)error;

/// 只读自检：当前触摸屏 SenderID、是否回退到固定值、最近一次注入提交摘要。
/// 不构造事件、不调用 dispatch、不改变屏幕状态；输出中的 submitted 仅表示事件已送入 IOHID。
- (NSString *)statusText;

@end

NS_ASSUME_NONNULL_END
