#import "ODSettingsLocalization.h"

static NSString *const kODSettingsLanguageEnvironment = @"ODEBUG_SETTINGS_LANG";
static NSString *const kODSettingsResourcesEnvironment = @"ODEBUG_SETTINGS_RESOURCES";

static NSDictionary<NSString *, NSString *> *sODSettingsTable;
static NSString *sODSettingsTableLanguage;
static NSString *sODSettingsTableResourcePath;

static BOOL ODSettingsIsSupportedLanguage(NSString *language) {
    return [language isEqualToString:@"en"] ||
           [language isEqualToString:@"zh-Hans"] ||
           [language isEqualToString:@"zh-Hant"];
}

static NSString *ODSettingsLanguageFromPreferred(NSString *preferred) {
    NSString *value = [preferred stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
    NSArray<NSString *> *parts = [value componentsSeparatedByString:@"-"];
    NSString *lower = parts.firstObject.lowercaseString;
    if ([lower isEqualToString:@"zh"]) {
        NSString *scriptOrRegion = parts.count > 1 ? parts[1].lowercaseString : @"";
        if ([scriptOrRegion isEqualToString:@"hant"] ||
            [scriptOrRegion isEqualToString:@"tw"] ||
            [scriptOrRegion isEqualToString:@"hk"] ||
            [scriptOrRegion isEqualToString:@"mo"]) {
            return @"zh-Hant";
        }
        return @"zh-Hans";
    }
    if ([lower isEqualToString:@"en"]) return @"en";
    return nil;
}

@implementation ODSettingsLocalization

+ (NSArray<NSString *> *)supportedLanguages {
    return @[@"en", @"zh-Hans", @"zh-Hant"];
}

+ (NSString *)currentLanguage {
    NSString *override = [[[NSProcessInfo processInfo] environment]
        objectForKey:kODSettingsLanguageEnvironment];
    if (override.length > 0) {
        NSString *resolved = ODSettingsLanguageFromPreferred(override);
        if (resolved.length > 0) return resolved;
    }
    for (NSString *preferred in [NSLocale preferredLanguages]) {
        NSString *resolved = ODSettingsLanguageFromPreferred(preferred);
        if (resolved.length > 0) return resolved;
    }
    return @"en";
}

+ (NSString *)resourcePath {
    NSString *override = [[[NSProcessInfo processInfo] environment]
        objectForKey:kODSettingsResourcesEnvironment];
    if (override.length > 0) return override;
    NSString *path = [[NSBundle bundleForClass:[self class]] resourcePath];
    if (path.length > 0) return path;
    return [[NSBundle mainBundle] resourcePath] ?: @"";
}

+ (NSDictionary<NSString *, NSString *> *)stringsForLanguage:(NSString *)language {
    if (!ODSettingsIsSupportedLanguage(language)) return @{};
    NSString *resources = [self resourcePath];
    @synchronized (self) {
        if (sODSettingsTable != nil &&
            [sODSettingsTableLanguage isEqualToString:language] &&
            [sODSettingsTableResourcePath isEqualToString:resources]) {
            return sODSettingsTable;
        }
    }
    NSString *file = [[resources stringByAppendingPathComponent:
        [language stringByAppendingPathExtension:@"lproj"]]
        stringByAppendingPathComponent:@"Localizable.strings"];
    NSData *data = [NSData dataWithContentsOfFile:file];
    NSDictionary<NSString *, NSString *> *loaded = @{};
    if (data.length > 0) {
        NSPropertyListFormat format = NSPropertyListOpenStepFormat;
        NSError *error = nil;
        id plist = [NSPropertyListSerialization propertyListWithData:data
            options:NSPropertyListImmutable format:&format error:&error];
        if ([plist isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary<NSString *, NSString *> *strings = [NSMutableDictionary dictionary];
            [(NSDictionary *)plist enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
                if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]]) {
                    strings[key] = value;
                }
            }];
            loaded = [strings copy];
        }
    }
    @synchronized (self) {
        sODSettingsTable = loaded;
        sODSettingsTableLanguage = language;
        sODSettingsTableResourcePath = resources;
    }
    return loaded;
}

+ (NSString *)localizedStringForKey:(NSString *)key {
    if (key.length == 0) return key;
    NSString *value = [self stringsForLanguage:[self currentLanguage]][key];
    return [value isKindOfClass:[NSString class]] && value.length > 0 ? value : key;
}

+ (void)reset {
    @synchronized (self) {
        sODSettingsTable = nil;
        sODSettingsTableLanguage = nil;
        sODSettingsTableResourcePath = nil;
    }
}

@end

NSString *ODSettingsLocalized(NSString *key) {
    return [ODSettingsLocalization localizedStringForKey:key ?: @""];
}

NSString *ODSettingsLocalizedFormat(NSString *format, ...) {
    NSString *localized = ODSettingsLocalized(format ?: @"");
    va_list arguments;
    va_start(arguments, format);
    NSString *result = [[NSString alloc] initWithFormat:localized arguments:arguments];
    va_end(arguments);
    return result ?: localized;
}
