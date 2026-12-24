//
//  TANReconIndex.m
//  ODebug
//
//  !idx 命令实现：加载/查询复刻索引，做声明签名与运行时签名比对，并按基线核对 trace 取值。
//  只读：不调用被查对象的业务方法，不写偏好，不修改 hook 状态。
//

#import "TANReconIndex.h"
#import "TANHookConsole.h"

static NSDictionary *gIndex = nil;
static NSString *gIndexPath = nil;
static NSArray<NSDictionary *> *gBaseline = nil;
static NSString *gBaselinePath = nil;

static NSString *const kDefaultIndexPath = @"/var/mobile/Library/Preferences/odbg-recon-index.json";
static NSString *const kUploadDir = @"/var/mobile/Library/Caches/ios-mcp-uploads";

// 默认索引路径：优先 Preferences 固定名；否则取上传目录里最新的 *odbg-recon-index.json。
// 上传目录是 ios-mcp 的落点，和 SpringBoard 同一视图，省掉一次额外拷贝。
static NSString *idxDefaultPath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:kDefaultIndexPath]) return kDefaultIndexPath;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:kUploadDir error:NULL];
    NSString *newest = nil;
    NSDate *newestDate = nil;
    for (NSString *name in names) {
        if (![name hasSuffix:@"odbg-recon-index.json"]) continue;
        NSString *path = [kUploadDir stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
        NSDate *date = attrs[NSFileModificationDate];
        if (newest == nil || [date compare:newestDate] == NSOrderedDescending) {
            newest = path;
            newestDate = date;
        }
    }
    return newest ?: kDefaultIndexPath;
}

static NSString *trim(NSString *text) {
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSArray<NSString *> *TANIdxSortedClasses(void);
static NSDictionary *TANIdxMethodsOfClass(NSString *className);

static NSUInteger TANIdxMethodCount(void) {
    NSUInteger count = 0;
    for (NSString *className in TANIdxSortedClasses()) {
        count += TANIdxMethodsOfClass(className).count;
    }
    return count;
}

static NSString *idxLoad(NSString *path, NSString **error) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data == nil) {
        *error = [NSString stringWithFormat:@"读不到 %@", path];
        return nil;
    }
    NSError *jsonError = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    if (![root isKindOfClass:[NSDictionary class]]) {
        *error = [NSString stringWithFormat:@"JSON 解析失败: %@", jsonError.localizedDescription ?: @"不是字典"];
        return nil;
    }
    NSDictionary *dict = (NSDictionary *)root;
    if (![dict[@"schema"] isEqualToString:@"odbg-recon-index-v1"]) {
        *error = [NSString stringWithFormat:@"schema 不符: %@", dict[@"schema"]];
        return nil;
    }
    if (![dict[@"classes"] isKindOfClass:[NSDictionary class]]) {
        *error = @"缺 classes";
        return nil;
    }
    gIndex = dict;
    gIndexPath = [path copy];
    return [NSString stringWithFormat:@"classes=%lu methods=%lu",
            (unsigned long)[dict[@"classes"] count], (unsigned long)TANIdxMethodCount()];
}

static NSArray<NSString *> *TANIdxSortedClasses(void) {
    if (gIndex == nil) return @[];
    NSDictionary *classes = gIndex[@"classes"];
    return [[classes allKeys] sortedArrayUsingSelector:@selector(compare:)];
}

static NSDictionary *TANIdxMethodsOfClass(NSString *className) {
    NSDictionary *classes = gIndex[@"classes"];
    NSDictionary *entry = classes[className];
    if (![entry isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *methods = entry[@"methods"];
    return [methods isKindOfClass:[NSDictionary class]] ? methods : nil;
}

NSString *TANIdxStatusText(void) {
    if (gIndex == nil) return nil;
    NSUInteger methods = 0, encoded = 0, recon = 0;
    for (NSString *className in TANIdxSortedClasses()) {
        NSDictionary *methodsDict = TANIdxMethodsOfClass(className);
        for (NSString *selector in methodsDict) {
            NSDictionary *record = methodsDict[selector];
            methods++;
            if ([record[@"encoding"] isKindOfClass:[NSString class]]) encoded++;
            if ([record[@"recon"] boolValue]) recon++;
        }
    }
    return [NSString stringWithFormat:@"索引 %@：classes=%lu methods=%lu 可映射签名=%lu 已复刻=%lu",
            gIndexPath, (unsigned long)TANIdxSortedClasses().count,
            (unsigned long)methods, (unsigned long)encoded, (unsigned long)recon];
}

static NSString *idxDescribeMethod(NSString *className, NSString *selector, NSDictionary *record) {
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@ %@", className, selector];
    NSString *encoding = [record[@"encoding"] isKindOfClass:[NSString class]] ? record[@"encoding"] : @"(未映射)";
    [line appendFormat:@"  %@", encoding];
    NSString *rva = [record[@"rva"] isKindOfClass:[NSString class]] ? record[@"rva"] : nil;
    if (rva.length) [line appendFormat:@"  RVA=%@", rva];
    if ([record[@"recon"] boolValue]) {
        NSString *file = [record[@"file"] isKindOfClass:[NSString class]] ? record[@"file"] : @"?";
        NSString *semantic = [record[@"semantic"] isKindOfClass:[NSString class]] ? record[@"semantic"] : @"?";
        [line appendFormat:@"  [已复刻 %@ ← %@]", semantic, file];
    } else {
        [line appendString:@"  [未复刻]"];
    }
    NSArray *uses = [record[@"uses"] isKindOfClass:[NSArray class]] ? record[@"uses"] : @[];
    if (uses.count) {
        [line appendFormat:@"  复刻代码引用: %@", [uses componentsJoinedByString:@", "]];
    }
    return line;
}

static NSString *idxFind(NSString *selector) {
    if (gIndex == nil) return @"❌ 未加载索引：先 !idx load [路径]";
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    for (NSString *className in TANIdxSortedClasses()) {
        NSDictionary *methods = TANIdxMethodsOfClass(className);
        NSDictionary *record = methods[selector];
        if (record == nil) continue;
        [hits addObject:idxDescribeMethod(className, selector, record)];
    }
    if (hits.count == 0) {
        return [NSString stringWithFormat:@"索引里没有 selector：%@（确认是否原版 2.0.1 头文件里的名字）", selector];
    }
    return [@"按 selector 命中：\n" stringByAppendingString:[hits componentsJoinedByString:@"\n"]];
}

static NSString *idxClass(NSString *className) {
    if (gIndex == nil) return @"❌ 未加载索引：先 !idx load [路径]";
    NSDictionary *methods = TANIdxMethodsOfClass(className);
    if (methods == nil) {
        return [NSString stringWithFormat:@"索引里没有类 %@；可用 !idx class 前缀过滤（见 !idx help）", className];
    }
    NSArray *sorted = [[methods allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
        [NSString stringWithFormat:@"%@ 方法=%lu", className, (unsigned long)sorted.count]];
    for (NSString *selector in sorted) {
        [lines addObject:idxDescribeMethod(className, selector, methods[selector])];
    }
    return [lines componentsJoinedByString:@"\n"];
}

static NSString *idxCheck(NSString *className, NSString *selector) {
    if (gIndex == nil) return @"❌ 未加载索引：先 !idx load [路径]";
    NSDictionary *methods = TANIdxMethodsOfClass(className);
    NSDictionary *record = methods ? methods[selector] : nil;
    if (record == nil) {
        return [NSString stringWithFormat:@"索引里没有 %@ %@", className, selector];
    }
    Class cls = NSClassFromString(className);
    if (cls == Nil) {
        return [NSString stringWithFormat:@"运行时没有类 %@（当前进程未加载对应镜像）", className];
    }
    SEL sel = NSSelectorFromString(selector);
    NSString *runtimeSig = TANHookNormalizedSignature(cls, sel);
    if (runtimeSig.length == 0) {
        return [NSString stringWithFormat:@"%@ 没有实例方法 %@", className, selector];
    }
    NSString *declared = [record[@"encoding"] isKindOfClass:[NSString class]] ? record[@"encoding"] : nil;
    NSMutableString *out = [NSMutableString stringWithFormat:
        @"%@ %@\n  运行时=%@\n  声明=%s\n",
        className, selector, runtimeSig, declared.length ? declared.UTF8String : "(未映射)"];
    if (declared.length == 0) {
        [out appendString:@"  ⇒ 声明含暂不支持的指针/结构，不能自动比对\n"];
    } else if ([declared isEqualToString:runtimeSig]) {
        [out appendString:@"  ⇒ MATCH（声明与运行时一致）\n"];
    } else {
        [out appendString:@"  ⇒ MISMATCH（先查头文件版本，再决定是否 trace）\n"];
    }
    [out appendFormat:@"  trace 模板%@", TANHookSupportsSignature(runtimeSig) ? @"支持" : @"不支持（先补模板）"];
    if ([record[@"recon"] boolValue]) {
        [out appendString:@"；该 selector 已有复刻实现，勿重复复刻\n"];
    }
    return out;
}

static NSString *idxBaseLoad(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data == nil) return [NSString stringWithFormat:@"读不到 %@", path];
    NSError *jsonError = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    NSArray *entries = [root isKindOfClass:[NSDictionary class]] ? root[@"entries"] : nil;
    if (![entries isKindOfClass:[NSArray class]]) {
        return [NSString stringWithFormat:@"基线格式应为 {\"entries\":[{selector,expect,note}]}: %@",
                jsonError.localizedDescription ?: @"缺 entries"];
    }
    gBaseline = entries;
    gBaselinePath = [path copy];
    return [NSString stringWithFormat:@"基线 %@：%lu 条", path, (unsigned long)entries.count];
}

static NSString *idxBaseCheck(void) {
    if (gBaseline.count == 0) return @"❌ 未加载基线：先 !idx base load <路径>";
    NSString *log = TANHookLogTailText(400);
    NSArray<NSString *> *lines = [log componentsSeparatedByString:@"\n"];
    NSMutableArray<NSString *> *report = [NSMutableArray array];
    NSUInteger pass = 0, diff = 0, missing = 0;
    for (NSDictionary *entry in gBaseline) {
        NSString *selector = entry[@"selector"];
        NSString *expect = entry[@"expect"];
        if (![selector isKindOfClass:[NSString class]] || ![expect isKindOfClass:[NSString class]]) continue;
        NSString *last = nil;
        for (NSString *line in lines) {
            if ([line containsString:selector]) last = line;
        }
        if (last == nil) {
            missing++;
            [report addObject:[NSString stringWithFormat:@"MISSING %@（日志窗口内没调用）", selector]];
        } else if ([last containsString:expect]) {
            pass++;
            [report addObject:[NSString stringWithFormat:@"PASS %@ 含 \"%@\"", selector, expect]];
        } else {
            diff++;
            [report addObject:[NSString stringWithFormat:@"DIFF %@ 期望含 \"%@\"，实际末行：%@",
                               selector, expect, last]];
        }
    }
    [report insertObject:[NSString stringWithFormat:
        @"基线对照 %@：PASS=%lu DIFF=%lu MISSING=%lu", gBaselinePath,
        (unsigned long)pass, (unsigned long)diff, (unsigned long)missing] atIndex:0];
    return [report componentsJoinedByString:@"\n"];
}

static NSString *idxHelp(void) {
    return @"!idx 复刻索引（原版头文件 + selector 映射表 + 基线对照）\n"
            "  !idx load [路径]              载入索引 JSON（默认 /var/mobile/Library/Preferences/odbg-recon-index.json）\n"
            "  !idx status                   当前索引统计\n"
            "  !idx find <selector>          按 selector 查类/声明签名/RVA/是否已复刻\n"
            "  !idx class <类名>             列一个类的全部方法（标注已复刻/未复刻）\n"
            "  !idx check <类名> <selector>  运行时签名 vs 头文件声明签名，并提示能否 trace\n"
            "  !idx base load <路径>         载入原生基线 {\"entries\":[{selector,expect,note}]}\n"
            "  !idx base check               用当前 trace 日志与基线逐条对照（不必再切回原版）\n"
            "  标注含义：已复刻=selector 映射表有源码/RVA；复刻代码引用=复刻源码里已出现该 selector\n"
            "说明：索引由 tools/odbg_recon_index.py 从 reference/class-dump、docs/reference/selector-map.md 与复刻源码生成。";
}

NSString *TANIdxHintForSelector(NSString *className, NSString *selector) {
    if (gIndex == nil || selector.length == 0) return nil;
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    NSDictionary *ownRecord = TANIdxMethodsOfClass(className)[selector];
    if (ownRecord != nil) {
        [hits addObject:idxDescribeMethod(className, selector, ownRecord)];
    }
    for (NSString *otherClass in TANIdxSortedClasses()) {
        if ([otherClass isEqualToString:className]) continue;
        NSDictionary *record = TANIdxMethodsOfClass(otherClass)[selector];
        if (record != nil && [record[@"recon"] boolValue]) {
            [hits addObject:idxDescribeMethod(otherClass, selector, record)];
        }
    }
    if (hits.count == 0) return nil;
    return [@"[!idx] " stringByAppendingString:[hits componentsJoinedByString:@" | "]];
}

NSString *TANIdxHandleCommand(NSString *raw) {
    NSString *rest = trim([raw substringFromIndex:MIN((NSUInteger)4, raw.length)]);
    if (rest.length == 0 || [rest isEqualToString:@"status"] || [rest isEqualToString:@"?"]) {
        return TANIdxStatusText() ?: idxHelp();
    }
    if ([rest isEqualToString:@"help"] || [rest isEqualToString:@"-h"]) {
        return idxHelp();
    }
    if ([rest hasPrefix:@"load"]) {
        NSString *path = trim([rest substringFromIndex:4]);
        if (path.length == 0) path = idxDefaultPath();
        NSString *error = nil;
        NSString *summary = idxLoad(path, &error);
        return summary ? [NSString stringWithFormat:@"✅ 索引已载入 %@", summary]
                       : [NSString stringWithFormat:@"❌ %@", error];
    }
    if ([rest hasPrefix:@"find "]) {
        return idxFind(trim([rest substringFromIndex:5]));
    }
    if ([rest hasPrefix:@"class "]) {
        return idxClass(trim([rest substringFromIndex:6]));
    }
    if ([rest hasPrefix:@"check "]) {
        NSString *arguments = trim([rest substringFromIndex:6]);
        NSRange space = [arguments rangeOfString:@" "];
        if (space.location == NSNotFound) return @"用法: !idx check <类名> <selector>";
        NSString *className = [arguments substringToIndex:space.location];
        NSString *selector = trim([arguments substringFromIndex:space.location + 1]);
        return idxCheck(className, selector);
    }
    if ([rest hasPrefix:@"base load "]) {
        return idxBaseLoad(trim([rest substringFromIndex:10]));
    }
    if ([rest hasPrefix:@"base check"]) {
        return idxBaseCheck();
    }
    return idxHelp();
}
