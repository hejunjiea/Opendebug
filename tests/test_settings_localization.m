#import <Foundation/Foundation.h>

#import "ODSettingsLocalization.h"
#import "ODSettingsStatus.h"

static void ODCheck(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static void ODSetLanguage(NSString *language) {
    if (language.length > 0) {
        setenv("ODEBUG_SETTINGS_LANG", language.UTF8String, 1);
    } else {
        unsetenv("ODEBUG_SETTINGS_LANG");
    }
    [ODSettingsLocalization reset];
}

static NSArray<NSString *> *ODPlaceholders(NSString *value) {
    NSRegularExpression *regex = [NSRegularExpression
        regularExpressionWithPattern:@"%(?:@|ld|lu|d|u|s|%)" options:0 error:nil];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    [regex enumerateMatchesInString:value options:0
                              range:NSMakeRange(0, value.length)
                         usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
        [tokens addObject:[value substringWithRange:match.range]];
    }];
    [tokens sortUsingSelector:@selector(compare:)];
    return tokens;
}

int main(void) {
    NSString *resources = nil;
    @autoreleasepool {
        resources = [[NSProcessInfo processInfo].environment
            objectForKey:@"ODEBUG_SETTINGS_RESOURCES"];
        ODCheck(resources.length > 0, @"离线测试必须显式提供本地化资源目录");
    }

    /// 语言覆盖支持完整标识与常见地区写法，最终只落到三套受支持资源。
    ODSetLanguage(@"en-US");
    ODCheck([[ODSettingsLocalization currentLanguage] isEqualToString:@"en"],
            @"en-US 应解析为 en");
    ODSetLanguage(@"zh-Hans-CN");
    ODCheck([[ODSettingsLocalization currentLanguage] isEqualToString:@"zh-Hans"],
            @"zh-Hans-CN 应解析为 zh-Hans");
    ODSetLanguage(@"zh-TW");
    ODCheck([[ODSettingsLocalization currentLanguage] isEqualToString:@"zh-Hant"],
            @"zh-TW 应解析为 zh-Hant");
    ODSetLanguage(@"zh_HK");
    ODCheck([[ODSettingsLocalization currentLanguage] isEqualToString:@"zh-Hant"],
            @"zh_HK 应解析为 zh-Hant");
    ODSetLanguage(@"zh-CN");
    ODCheck([[ODSettingsLocalization currentLanguage] isEqualToString:@"zh-Hans"],
            @"zh-CN 应解析为 zh-Hans");
    ODSetLanguage(@"");
    NSString *preferredResult = [ODSettingsLocalization currentLanguage];
    ODCheck([[ODSettingsLocalization supportedLanguages] containsObject:preferredResult],
            @"未覆盖时当前系统语言应回落到受支持的语言");

    /// 三表键集合、内容非空、占位符一致；英文不含汉字，繁体不是简体表的复制。
    NSDictionary<NSString *, NSString *> *en =
        [ODSettingsLocalization stringsForLanguage:@"en"];
    NSDictionary<NSString *, NSString *> *hans =
        [ODSettingsLocalization stringsForLanguage:@"zh-Hans"];
    NSDictionary<NSString *, NSString *> *hant =
        [ODSettingsLocalization stringsForLanguage:@"zh-Hant"];
    ODCheck(en.count == 224 && hans.count == 224 && hant.count == 224,
            @"每套本地化资源应包含 224 条有效文案");
    ODCheck([[NSSet setWithArray:en.allKeys] isEqualToSet:[NSSet setWithArray:hans.allKeys]],
            @"en 与 zh-Hans 键集合必须一致");
    ODCheck([[NSSet setWithArray:en.allKeys] isEqualToSet:[NSSet setWithArray:hant.allKeys]],
            @"en 与 zh-Hant 键集合必须一致");
    ODCheck([ODSettingsLocalization stringsForLanguage:@"fr"].count == 0,
            @"不支持的语言标识应返回空表");

    NSRegularExpression *hanRegex = [NSRegularExpression
        regularExpressionWithPattern:@"[\\x{3400}-\\x{9fff}]" options:0 error:nil];
    NSUInteger traditionalDifferences = 0;
    for (NSString *key in en.allKeys) {
        NSString *enValue = en[key];
        NSString *hansValue = hans[key];
        NSString *hantValue = hant[key];
        ODCheck(enValue.length > 0 && hansValue.length > 0 && hantValue.length > 0,
                @"本地化值不能为空");
        if ([hanRegex firstMatchInString:key options:0
                                  range:NSMakeRange(0, key.length)] != nil) {
            ODCheck(![enValue isEqualToString:key], @"英文表不应保留中文键作为文案");
        }
        ODCheck([hansValue isEqualToString:key], @"简体表应保留原始汉语文案");
        if (![hansValue isEqualToString:hantValue]) traditionalDifferences++;
        ODCheck([hanRegex firstMatchInString:enValue options:0
                                      range:NSMakeRange(0, enValue.length)] == nil,
                @"英文文案不应混入汉字");
        ODCheck([ODPlaceholders(enValue) isEqualToArray:ODPlaceholders(hansValue)] &&
                [ODPlaceholders(enValue) isEqualToArray:ODPlaceholders(hantValue)],
                @"译文必须保留格式占位符");
    }
    ODCheck(traditionalDifferences >= 180, @"繁体表应覆盖主要可见文案的用词转换");
    ODCheck([en[@"修改后按现有流程生效"]
        isEqualToString:@"Changes take effect through the existing restart flow"],
        @"英文表应使用审校后的设备重启说明");
    ODCheck([hant[@"修改后按现有流程生效"] isEqualToString:@"修改後按現有流程生效"],
            @"繁体表应包含自然顿转与用词");
    ODCheck([hant[@"屏幕与界面"] isEqualToString:@"螢幕與介面"],
            @"繁体表应采用台湾/香港常见界面术语");

    /// 运行期查表、格式化、缺失键与缺资源回退。
    ODSetLanguage(@"en");
    ODCheck([ODSettingsLocalized(@"保存") isEqualToString:@"Save"], @"英文保存按钮");
    ODCheck([ODSettingsLocalized(@"不存在的键") isEqualToString:@"不存在的键"],
            @"缺少键应回退原文");
    ODCheck([ODSettingsLocalized(@"") isEqualToString:@""], @"空键应安全回退");
    ODCheck([ODSettingsLocalizedFormat(@"%@（%ld/%ld 可用）", @"View Phone", (long)3, (long)5)
             isEqualToString:@"View Phone (3/5 available)"], @"英文分组标题格式化");
    ODCheck([ODSettingsLocalizedFormat(@"%@（构建 %@）", @"1.2.3", @"203")
             isEqualToString:@"1.2.3 (Build 203)"], @"英文构建信息格式化");
    setenv("ODEBUG_SETTINGS_LANG", "zh-Hant", 1);
    ODCheck([ODSettingsLocalized(@"保存") isEqualToString:@"儲存"],
            @"切换语言后应自动读取相应缓存表");
    ODCheck([ODSettingsLocalizedFormat(@"%@（构建 %@）", @"1.2.3", @"203")
             isEqualToString:@"1.2.3（構建 203）"], @"繁体构建信息格式化");
    ODSetLanguage(@"zh-Hans");
    ODCheck([ODSettingsLocalized(@"保存") isEqualToString:@"保存"], @"简体保持中文原文");
    setenv("ODEBUG_SETTINGS_RESOURCES", "/tmp/opendebug-missing-settings-resources", 1);
    [ODSettingsLocalization reset];
    ODCheck([ODSettingsLocalized(@"保存") isEqualToString:@"保存"], @"缺资源时回退键且不崩溃");
    setenv("ODEBUG_SETTINGS_RESOURCES", resources.UTF8String, 1);
    [ODSettingsLocalization reset];
    ODCheck([ODSettingsLocalized(@"保存") isEqualToString:@"保存"], @"恢复资源后可重新加载");

    /// 缓存的能力目录也要随语言刷新标题、摘要和所属分组。
    ODSetLanguage(@"en");
    ODSettingsCapabilityInfo *tap = [ODSettingsStatus capabilityNamed:@"tap_screen"];
    ODCheck([tap.title isEqualToString:@"Tap Screen"], @"英文能力标题");
    ODCheck([tap.summary isEqualToString:@"Tap the screen at coordinates"], @"英文能力说明");
    ODCheck([tap.groupName isEqualToString:@"Screen & UI"], @"英文能力分组");
    NSArray<ODSettingsGroupInfo *> *groups = [ODSettingsStatus groups];
    ODCheck(groups.count == 5 && [groups.firstObject.name isEqualToString:@"Screen & UI"] &&
            groups.firstObject.capabilities.count == 14, @"英文分组目录");
    setenv("ODEBUG_SETTINGS_LANG", "zh-TW", 1);
    [ODSettingsLocalization reset];
    ODCheck([tap.title isEqualToString:@"點擊螢幕"], @"已缓存能力的繁体标题");
    ODCheck([tap.summary isEqualToString:@"按坐標點擊螢幕"], @"已缓存能力的繁体说明");
    ODCheck([tap.groupName isEqualToString:@"螢幕與介面"], @"已缓存能力的繁体分组");
    groups = [ODSettingsStatus groups];
    ODCheck([groups.firstObject.name isEqualToString:@"螢幕與介面"] &&
            [groups.firstObject.capabilities.firstObject.title isEqualToString:@"點擊螢幕"],
            @"繁体分组应继续匹配已缓存的能力");
    ODSettingsSummary *summary = [ODSettingsStatus summaryForSnapshot:nil now:[NSDate date]
        view:YES control:YES system:NO bindAll:NO];
    ODCheck([summary.availabilityTitle isEqualToString:@"未知"] &&
            [summary.operatorTitle isEqualToString:@"未知"] &&
            [summary.connectionTitle isEqualToString:@"本機"], @"繁体状态摘要");
    ODSetLanguage(@"en");
    summary = [ODSettingsStatus summaryForSnapshot:nil now:[NSDate date]
        view:YES control:YES system:NO bindAll:NO];
    ODCheck([summary.availabilityTitle isEqualToString:@"Unknown"] &&
            [summary.operatorTitle isEqualToString:@"Unknown"] &&
            [summary.connectionTitle isEqualToString:@"On-Device"], @"英文状态摘要");
    ODSetLanguage(@"zh-Hant");
    NSArray<ODSettingsCapabilityStatusInfo *> *states = [ODSettingsStatus
        statesForSnapshot:nil view:YES control:YES system:YES];
    ODCheck(states.count == 46 && [states.firstObject.stateTitle isEqualToString:@"未支援"],
            @"繁体能力三态标题");
    ODSetLanguage(@"en");
    states = [ODSettingsStatus statesForSnapshot:nil view:YES control:YES system:YES];
    ODCheck(states.count == 46 && [states.firstObject.stateTitle isEqualToString:@"Unsupported"],
            @"英文能力三态标题");

    printf("设置页多语言加载、回退、格式化与动态状态测试通过\n");
    return 0;
}
