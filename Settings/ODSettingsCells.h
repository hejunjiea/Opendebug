#import <UIKit/UIKit.h>
#import <Preferences/PSTableCell.h>

NS_ASSUME_NONNULL_BEGIN

@interface ODSettingsStatusCell : PSTableCell
@end

@interface ODSettingsSwitchCell : PSTableCell
@end

@interface ODSettingsLinkCell : PSTableCell
@end

@interface ODSettingsCapabilityCell : PSTableCell
@end

@interface ODSettingsTokenCell : PSTableCell
@property (nonatomic, strong, readonly) UITextField *textField;
@end

/// 数字输入单元格：标题在左、右对齐数字键盘输入框（MCP 监听端口）。
@interface ODSettingsPortCell : PSTableCell
@property (nonatomic, strong, readonly) UITextField *textField;
@end

@interface ODSettingsHelpCell : PSTableCell
@end

NS_ASSUME_NONNULL_END
