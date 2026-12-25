#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 返回当前 Settings 语言（en / zh-Hans / zh-Hant）下 key 对应的文案；缺资源或缺少该 key 时原样返回 key。
FOUNDATION_EXPORT NSString *ODSettingsLocalized(NSString *key);
/// 先本地化格式串，再用剩余参数格式化（占位符必须与各语言表保持一致）。
FOUNDATION_EXPORT NSString *ODSettingsLocalizedFormat(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

/// Settings 多语言资源加载器。测试可在进程内设置 ODEBUG_SETTINGS_LANG / ODEBUG_SETTINGS_RESOURCES 后调用 reset。
@interface ODSettingsLocalization : NSObject
+ (NSArray<NSString *> *)supportedLanguages;
+ (NSString *)currentLanguage;
+ (NSDictionary<NSString *, NSString *> *)stringsForLanguage:(NSString *)language;
+ (NSString *)localizedStringForKey:(NSString *)key;
+ (void)reset;
@end

NS_ASSUME_NONNULL_END
