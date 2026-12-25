// ODClipboardCapabilities.m — 批次 2 剪贴板能力（文本为主，内容绝不写日志）
#import "ODCapability.h"
#import "ODCapabilitySupport.h"
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>

static NSString *ODClipboardSHA1(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return nil;
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static void ODClipboardCollectStrings(id object, NSMutableArray<NSString *> *strings) {
    if (!object || object == [NSNull null]) return;
    if ([object isKindOfClass:[NSString class]]) {
        if ([(NSString *)object length] > 0) [strings addObject:(NSString *)object];
        return;
    }
    if ([object isKindOfClass:[NSURL class]]) {
        NSString *value = [(NSURL *)object absoluteString];
        if (value.length > 0) [strings addObject:value];
        return;
    }
    if ([object isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)object) ODClipboardCollectStrings(item, strings);
        return;
    }
    if ([object isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dictionary = (NSDictionary *)object;
        for (id key in dictionary) ODClipboardCollectStrings(dictionary[key], strings);
    }
}

/// iOS 16+ 可能是 bplist，旧版可能是二进制条目；直接读取缓存只能作为只读兜底。
static NSDictionary *ODClipboardReadCache(void) {
    NSArray<NSString *> *roots = @[
        @"/private/var/mobile/Library/Caches/com.apple.Pasteboard",
        @"/var/mobile/Library/Caches/com.apple.Pasteboard",
        @"/var/jb/private/var/mobile/Library/Caches/com.apple.Pasteboard",
        @"/var/jb/var/mobile/Library/Caches/com.apple.Pasteboard",
    ];
    NSString *root = nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *candidate in roots) {
        BOOL isDirectory = NO;
        if ([fm fileExistsAtPath:candidate isDirectory:&isDirectory] && isDirectory) {
            root = candidate;
            break;
        }
    }
    NSString *hash = ODClipboardSHA1(@"com.apple.UIKit.pboard.general");
    NSString *directory = (root && hash) ? [root stringByAppendingPathComponent:hash] : nil;
    NSArray<NSString *> *files = directory
        ? [fm contentsOfDirectoryAtPath:directory error:nil] : nil;
    if (files.count == 0) return nil;

    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    for (NSString *name in files) {
        if ([name isEqualToString:@"Manifest.plist"]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDictionary *attributes = [fm attributesOfItemAtPath:path error:nil];
        NSDate *date = attributes[NSFileModificationDate];
        [items addObject:@{@"path": path, @"date": date ?: [NSDate distantPast]}];
    }
    [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"date"] compare:a[@"date"]];
    }];

    NSMutableArray<NSString *> *strings = [NSMutableArray array];
    BOOL hasImage = NO;
    BOOL hasURL = NO;
    for (NSDictionary *item in items) {
        NSData *data = [NSData dataWithContentsOfFile:item[@"path"]];
        if (data.length == 0 || data.length > 2 * 1024 * 1024) continue;
        id plist = [NSPropertyListSerialization propertyListWithData:data
                                                              options:NSPropertyListImmutable
                                                               format:nil error:nil];
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        ODClipboardCollectStrings(plist, found);
        for (NSString *value in found) {
            NSString *lower = value.lowercaseString;
            if ([lower containsString:@"public.png"] || [lower containsString:@"public.jpeg"] ||
                [lower containsString:@"public.heic"] || [lower containsString:@"public.tiff"]) {
                hasImage = YES;
            }
            if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] ||
                [lower hasPrefix:@"file://"]) {
                hasURL = YES;
            }
        }
        [strings addObjectsFromArray:found];
    }
    NSString *text = strings.firstObject;
    if (!text && !hasImage && !hasURL) return nil;
    return @{
        @"text": text ?: [NSNull null],
        @"hasImage": @(hasImage),
        @"hasURL": @(hasURL),
        @"source": @"cache",
    };
}

static NSDictionary *ODClipboardReadDirect(void) {
    __block NSString *text = nil;
    __block NSString *url = nil;
    __block BOOL hasImage = NO;
    __block BOOL hasURL = NO;
    __block BOOL hasStrings = NO;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
            hasStrings = pasteboard.hasStrings;
            hasImage = pasteboard.hasImages;
            hasURL = pasteboard.hasURLs;
            if (hasStrings) text = pasteboard.string;
            if (hasURL) url = pasteboard.URL.absoluteString;
        } @catch (__unused NSException *exception) {
        }
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) != 0) {
        return nil;
    }
    if (!hasStrings && !hasImage && !hasURL) return nil;
    return @{
        @"text": text ?: [NSNull null],
        @"url": url ?: [NSNull null],
        @"hasImage": @(hasImage),
        @"hasURL": @(hasURL),
        @"source": @"pasteboard",
    };
}

static ODResult *ODCap_get_clipboard(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)p; (void)req;
    NSDictionary *info = ODClipboardReadDirect();
    if (!info) info = ODClipboardReadCache();
    if (!info) {
        info = @{@"text": [NSNull null], @"hasImage": @NO, @"hasURL": @NO, @"cacheMiss": @YES};
    }
    return [ODResult okWithPayload:info message:ODSupportJSONText(info)];
}

static ODResult *ODCap_set_clipboard(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    id value = p[@"text"];
    if (![value isKindOfClass:[NSString class]]) {
        return [ODResult error:ODCodeInvalidArgument message:@"text 必须是字符串"];
    }
    NSString *text = (NSString *)value;
    __block BOOL ok = NO;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            [UIPasteboard generalPasteboard].string = text;
            ok = YES;
        } @catch (__unused NSException *exception) {
        }
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0) {
        return [ODResult error:ODCodeTimeout message:@"剪贴板写入超时（pasteboardd 无响应）"];
    }
    if (!ok) return [ODResult error:ODCodeFailed message:@"Failed to update clipboard"];
    return [ODResult okWithMessage:@"Clipboard updated"];
}

OD_CAPABILITY(@"get_clipboard", OD_RISK_VIEW, @"读取剪贴板文本、URL 与图片状态",
    @"{\"type\":\"object\",\"properties\":{}}", ODCap_get_clipboard)
OD_CAPABILITY(@"set_clipboard", OD_RISK_CONTROL, @"写入纯文本到剪贴板",
    @"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},\"required\":[\"text\"]}", ODCap_set_clipboard)
