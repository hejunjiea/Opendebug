#import "TANReverseEvidence.h"
#import "TANFunctionTrace.h"
#import "TANSettingsImageEvidence.h"
#import "TANWindowStateEvidence.h"

#import <dlfcn.h>
#import <errno.h>
#import <stdlib.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>

// Apple dyld_priv.h ABI: iOS 10+ UUID and iOS 11+ current-cache range.
// Weak imports keep older runtimes loadable; each command checks availability.
extern bool _dyld_get_shared_cache_uuid(uuid_t uuid) __attribute__((weak_import));
extern const void *_dyld_get_shared_cache_range(size_t *length) __attribute__((weak_import));

#if __has_include(<UIKit/UIKit.h>)
#import <UIKit/UIKit.h>
#define TANRE_HAS_UIKIT 1
#else
#define TANRE_HAS_UIKIT 0
#endif

#if __has_feature(ptrauth_calls)
#import <ptrauth.h>
#endif

static const NSUInteger TANREMaxEvidenceBytes = 4 * 1024 * 1024;
static const NSUInteger TANREMaxRecordBytes = 1024 * 1024;

static BOOL gTANREActive = NO;
static NSMutableDictionary<NSString *, id> *gTANREDocument = nil;
static NSMutableDictionary<NSString *, id> *gTANREPendingRecord = nil;
static NSString *gTANREPath = nil;
static NSString *gTANRELastPath = nil;
static NSUInteger gTANREOutputBytes = 0;
static BOOL gTANRETruncated = NO;

static NSString *TANRETrim(NSString *value) {
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSArray<NSString *> *TANRETokens(NSString *value) {
    NSArray<NSString *> *parts = [value componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
}

static NSString *TANREISO8601Date(NSDate *date) {
    static NSISO8601DateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSISO8601DateFormatter alloc] init];
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime |
                                  NSISO8601DateFormatWithFractionalSeconds;
    });
    return [formatter stringFromDate:date ?: [NSDate date]];
}

static NSString *TANREBootSessionID(void) {
    size_t size = 0;
    if (sysctlbyname("kern.bootsessionuuid", NULL, &size, NULL, 0) != 0 ||
        size < 2 || size > 256) {
        return @"unavailable";
    }
    char value[257] = {0};
    if (sysctlbyname("kern.bootsessionuuid", value, &size, NULL, 0) != 0) {
        return @"unavailable";
    }
    value[MIN(size, sizeof(value) - 1)] = '\0';
    return [NSString stringWithUTF8String:value] ?: @"unavailable";
}

static BOOL TANREReadableAddress(const void *pointer) {
    if (!pointer) return NO;
    vm_address_t address = (vm_address_t)(uintptr_t)pointer;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;
    kern_return_t result = vm_region_64(mach_task_self(), &address, &size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &objectName);
    return result == KERN_SUCCESS && (info.protection & VM_PROT_READ);
}

/// 读取自身进程内存时使用内核 copyout 接口。即使 vm_region 与并发解映射
/// 之间存在竞态，mach_vm_read_overwrite 也只返回错误，不会在用户态 SIGSEGV。
static BOOL TANREReadTaskMemory(void *destination, uintptr_t source,
                                size_t length) {
    if (!destination || !source || length == 0) return NO;
    vm_size_t copied = 0;
    kern_return_t result = vm_read_overwrite(
        mach_task_self(),
        (vm_address_t)source,
        (vm_size_t)length,
        (vm_address_t)(uintptr_t)destination,
        &copied);
    return result == KERN_SUCCESS && copied == length;
}

static BOOL TANREParseHex(NSString *text, unsigned long long *value) {
    NSScanner *scanner = [NSScanner scannerWithString:text ?: @""];
    return [scanner scanHexLongLong:value] && *value != 0;
}

static uintptr_t TANREStripPAC(uintptr_t value) {
#if __has_feature(ptrauth_calls)
    return (uintptr_t)ptrauth_strip((void *)value, ptrauth_key_asia);
#else
    return value;
#endif
}

/// 只通过已映射对象头验证 isa，避免对已释放或竞态失效的对象发送
/// object_getClass/object_getIvar。只要 isa 不在 runtime 类表内就直接拒绝。
static Class TANREValidatedClassForObjectAddress(uintptr_t address) {
    if (address < UINT64_C(0x100000000)) {
        return Nil;
    }
    uintptr_t isa = 0;
    if (!TANREReadTaskMemory(&isa, address, sizeof(isa))) {
        return Nil;
    }
    isa = TANREStripPAC(isa);
    if (!isa || (isa & (uintptr_t)0x7) != 0 ||
        !TANREReadableAddress((const void *)isa)) {
        return Nil;
    }

    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return Nil;
    Class *classes = (Class *)calloc((size_t)count, sizeof(Class));
    if (!classes) return Nil;
    count = objc_getClassList(classes, count);
    Class result = Nil;
    for (int index = 0; index < count; index++) {
        if (TANREStripPAC((uintptr_t)classes[index]) == isa) {
            result = classes[index];
            break;
        }
    }
    free(classes);
    return result;
}

static const struct mach_header *TANREImageHeader(NSString *filter,
                                                   const char **matchedPath,
                                                   NSString **error) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *path = _dyld_get_image_name(i);
        if (!path) continue;
        NSString *module = @(path);
        if (filter.length && ![module localizedCaseInsensitiveContainsString:filter]) continue;
        if (matchedPath) *matchedPath = path;
        return _dyld_get_image_header(i);
    }
    if (error) {
        *error = [NSString stringWithFormat:@"当前进程没有匹配模块: %@", filter ?: @""];
    }
    return NULL;
}

static NSString *TANREAddressInfo(NSString *argument) {
    NSArray<NSString *> *parts = TANRETokens(argument);
    if (parts.count < 2) return @"用法: !re addr <模块片段> <0x运行时地址|+0x文件偏移>";
    NSString *moduleFilter = parts[0];
    NSString *target = parts[1];
    const char *matchedPath = NULL;
    NSString *error = nil;
    const struct mach_header *header = TANREImageHeader(moduleFilter, &matchedPath, &error);
    if (!header) return [NSString stringWithFormat:@"❌ %@", error];

    uintptr_t base = (uintptr_t)header;
    uintptr_t offset = 0;
    uintptr_t runtimeAddress = 0;
    NSString *offsetText = target;
    if ([offsetText hasPrefix:@"+"]) offsetText = [offsetText substringFromIndex:1];
    unsigned long long parsed = 0;
    if (!TANREParseHex(offsetText, &parsed)) {
        return [NSString stringWithFormat:@"❌ 无法解析地址或偏移: %@", target];
    }

    if ([target hasPrefix:@"+"] || [target.lowercaseString hasPrefix:@"offset="]) {
        offset = (uintptr_t)parsed;
        runtimeAddress = base + offset;
    } else {
        runtimeAddress = TANREStripPAC((uintptr_t)parsed);
        if (runtimeAddress < base) {
            return [NSString stringWithFormat:
                @"❌ 地址 0x%llx 低于模块基址 0x%llx",
                (unsigned long long)runtimeAddress, (unsigned long long)base];
        }
        offset = runtimeAddress - base;
    }
    return [NSString stringWithFormat:
        @"module=%@\nloadAddress=0x%llx\nruntimeAddress=0x%llx\n"
        @"idaOffset=0x%llx\ncanonicalAddress=0x%llx\n",
        matchedPath ? @(matchedPath) : moduleFilter,
        (unsigned long long)base,
        (unsigned long long)runtimeAddress,
        (unsigned long long)offset,
        (unsigned long long)(base + offset)];
}

// 只查询本进程共享缓存元数据。ABI：Apple dyld/include/mach-o/dyld_priv.h:450–464。
// UUID、真实range和整数边界校验通过后才dladdr；不调用目标地址。
static NSString *TANRECacheSymbol(NSString *argument) {
    NSArray<NSString *> *parts = TANRETokens(argument);
    if (parts.count != 2) return @"用法: !re cache-symbol <cacheUUID> <offset>";
    NSString *requestedUUID = parts[0].lowercaseString;
    if (requestedUUID.length == 36) {
        for (NSNumber *position in @[@8, @13, @18, @23])
            if ([requestedUUID characterAtIndex:position.unsignedIntegerValue] != '-')
                return @"❌ cacheUUID 格式非法";
        requestedUUID = [requestedUUID stringByReplacingOccurrencesOfString:@"-" withString:@""];
    }
    NSCharacterSet *notHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
    if (requestedUUID.length != 32 || [requestedUUID rangeOfCharacterFromSet:notHex].location != NSNotFound)
        return @"❌ cacheUUID 格式非法";
    NSString *offsetText = parts[1].lowercaseString;
    BOOL hex = [offsetText hasPrefix:@"0x"];
    NSString *digits = hex ? [offsetText substringFromIndex:2] : offsetText;
    NSCharacterSet *invalid = hex ? notHex : [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    if (!digits.length || [digits rangeOfCharacterFromSet:invalid].location != NSNotFound)
        return @"❌ offset 必须是无符号十进制或0x十六进制全串";
    errno = 0;
    char *end = NULL;
    unsigned long long offset = strtoull(digits.UTF8String, &end, hex ? 16 : 10);
    if (errno == ERANGE || !end || *end)
        return @"❌ offset 超出整数范围或格式非法";
    if (!_dyld_get_shared_cache_uuid || !_dyld_get_shared_cache_range)
        return @"unsupported: 当前系统缺少共享缓存 UUID/range API";
    uuid_t actualUUID;
    size_t cacheSize = 0;
    const uint8_t *cacheBase = _dyld_get_shared_cache_range(&cacheSize);
    if (!_dyld_get_shared_cache_uuid(actualUUID) || !cacheBase || !cacheSize)
        return @"unsupported: 当前进程无法取得共享缓存 UUID/range";
    char uuidText[37];
    uuid_unparse_lower(actualUUID, uuidText);
    NSString *actual = [[@(uuidText) stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
    if (![actual isEqualToString:requestedUUID])
        return [NSString stringWithFormat:@"cacheUUID=%@ cacheSize=0x%zx matched=no\n❌ cacheUUID 不匹配", actual, cacheSize];
    if (offset >= cacheSize)
        return [NSString stringWithFormat:@"cacheUUID=%@ cacheSize=0x%zx matched=yes\n❌ offset 越界", actual, cacheSize];
    if (offset > UINTPTR_MAX - (uintptr_t)cacheBase)
        return [NSString stringWithFormat:@"cacheUUID=%@ cacheSize=0x%zx matched=yes\n❌ 地址溢出", actual, cacheSize];
    Dl_info info = {0};
    uintptr_t address = (uintptr_t)cacheBase + (uintptr_t)offset;
    if (!dladdr((const void *)address, &info) || !info.dli_fname || !info.dli_sname || !info.dli_saddr || (uintptr_t)info.dli_saddr > address)
        return [NSString stringWithFormat:@"cacheUUID=%@ cacheSize=0x%zx matched=yes\nunresolved: 地址没有可用符号元数据", actual, cacheSize];
    return [NSString stringWithFormat:@"cacheUUID=%@ cacheSize=0x%zx matched=yes\npath=%@\nsymbol=%@\nsymbolOffset=0x%llx\n", actual, cacheSize, @(info.dli_fname), @(info.dli_sname), (unsigned long long)(address - (uintptr_t)info.dli_saddr)];
}

static NSString *TANREJSString(NSString *value) {
    NSString *escaped = [value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
    return [NSString stringWithFormat:@"\"%@\"", escaped];
}

static NSString *TANREFridaScript(NSString *argument) {
    NSArray<NSString *> *parts = TANRETokens(argument);
    if (parts.count < 3) return @"用法: !re frida <模块名> <IDA偏移> <selector>";
    NSString *module = parts[0];
    NSString *offsetText = parts[1];
    if ([offsetText hasPrefix:@"+"]) offsetText = [offsetText substringFromIndex:1];
    unsigned long long offset = 0;
    if (!TANREParseHex(offsetText, &offset)) {
        return [NSString stringWithFormat:@"❌ IDA 偏移无效: %@", parts[1]];
    }
    NSString *selector = [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)]
        componentsJoinedByString:@" "];
    NSString *moduleLiteral = TANREJSString(module);
    NSString *selectorLiteral = TANREJSString(selector);
    return [NSString stringWithFormat:
        @"// Generated by ODebug !re frida; review before execution.\n"
        @"const module = Process.getModuleByName(%@);\n"
        @"const target = module.base.add(0x%llx);\n"
        @"let sequence = 0;\n"
        @"Interceptor.attach(target, {\n"
        @"  onEnter(args) {\n"
        @"    this.seq = ++sequence;\n"
        @"    this.self = args[0];\n"
        @"    send({event: 'enter', seq: this.seq, selector: %@,\n"
        @"          self: this.self.toString(), module: module.name});\n"
        @"  },\n"
        @"  onLeave(retval) {\n"
        @"    send({event: 'leave', seq: this.seq, selector: %@,\n"
        @"          retval: retval.toString()});\n"
        @"  }\n"
        @"});\n",
        moduleLiteral, offset, selectorLiteral, selectorLiteral];
}

static id TANREResolveTarget(NSString *token, BOOL *isClass, NSString **error) {
    if (isClass) *isClass = NO;
    if (token.length == 0) {
        if (error) *error = @"缺少对象地址或类名";
        return nil;
    }
    if ([token hasPrefix:@"0x"] || [token hasPrefix:@"0X"]) {
        unsigned long long address = 0;
        if (!TANREParseHex(token, &address) ||
            !TANREReadableAddress((const void *)(uintptr_t)address)) {
            if (error) *error = [NSString stringWithFormat:@"地址不可读或无效: %@", token];
            return nil;
        }
        return (__bridge id)(const void *)(uintptr_t)address;
    }
    Class cls = NSClassFromString(token);
    if (!cls) {
        if (error) *error = [NSString stringWithFormat:@"类不存在: %@", token];
        return nil;
    }
    if (isClass) *isClass = YES;
    return cls;
}

static NSString *TANRESafeName(NSString *name) {
    NSMutableString *safe = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"];
    for (NSUInteger i = 0; i < name.length && safe.length < 64; i++) {
        unichar character = [name characterAtIndex:i];
        [safe appendFormat:@"%C", (unichar)([allowed characterIsMember:character] ? character : '-')];
    }
    return safe.length ? safe : @"session";
}

static NSString *TANREEvidenceDirectory(void) {
    const char *override = getenv("ODEBUG_RE_EVIDENCE_DIR");
    if (override && override[0]) return @(override);
    return @"/var/mobile/Library/Preferences/ODebugRE";
}

static NSDictionary *TANRESessionBase(NSString *name) {
    NSProcessInfo *process = [NSProcessInfo processInfo];
    return @{
        @"format": @"odebug-re-evidence-v1",
        @"name": name ?: @"session",
        @"startedAt": TANREISO8601Date(nil),
        @"pid": @(getpid()),
        @"process": process.processName ?: @"unknown",
        @"executable": process.arguments.firstObject ?: @"unknown",
        @"bundleIdentifier": [NSBundle mainBundle].bundleIdentifier ?: @"unknown",
        @"bootSessionID": TANREBootSessionID(),
        @"inputs": [NSMutableDictionary dictionary],
        @"records": [NSMutableArray array],
    };
}

static BOOL TANREPersist(NSString **error) {
    if (!gTANREActive || !gTANREPath || !gTANREDocument) return NO;
    NSError *jsonError = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:gTANREDocument
        options:(NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys) error:&jsonError];
    if (!data) {
        if (error) *error = jsonError.localizedDescription ?: @"JSON 编码失败";
        return NO;
    }
    if (![data writeToFile:gTANREPath options:NSDataWritingAtomic error:&jsonError]) {
        if (error) *error = jsonError.localizedDescription ?: @"证据文件写入失败";
        return NO;
    }
    chmod(gTANREPath.fileSystemRepresentation, 0644);
    return YES;
}

static void TANREFinishPendingRecord(void) {
    if (!gTANREActive || !gTANREPendingRecord) return;
    gTANREPendingRecord[@"endedAt"] = TANREISO8601Date(nil);
    NSMutableArray *records = gTANREDocument[@"records"];
    [records addObject:gTANREPendingRecord];
    gTANREPendingRecord = nil;
    TANREPersist(NULL);
}

void TANREBeginCommand(NSString *command) {
    if (!gTANREActive) return;
    TANREFinishPendingRecord();
    gTANREPendingRecord = [@{
        @"command": command ?: @"",
        @"startedAt": TANREISO8601Date(nil),
        @"output": [NSMutableString string],
        @"truncated": @NO,
    } mutableCopy];
}

void TANREAppendOutput(NSString *output) {
    if (!gTANREActive || !gTANREPendingRecord || output.length == 0) return;
    if (gTANREOutputBytes >= TANREMaxEvidenceBytes) {
        if (!gTANRETruncated) {
            gTANRETruncated = YES;
            gTANREDocument[@"truncated"] = @YES;
            NSMutableString *value = gTANREPendingRecord[@"output"];
            [value appendString:@"\n[evidence output limit reached]\n"];
            gTANREPendingRecord[@"truncated"] = @YES;
        }
        return;
    }

    NSMutableString *value = gTANREPendingRecord[@"output"];
    NSUInteger room = MIN(TANREMaxRecordBytes > value.length ? TANREMaxRecordBytes - value.length : 0,
                          TANREMaxEvidenceBytes - gTANREOutputBytes);
    NSUInteger added = MIN(output.length, room);
    if (added) {
        [value appendString:[output substringToIndex:added]];
        if (added < output.length || ![output hasSuffix:@"\n"]) [value appendString:@"\n"];
        gTANREOutputBytes += added;
    }
    if (added < output.length || value.length >= TANREMaxRecordBytes) {
        gTANREPendingRecord[@"truncated"] = @YES;
    }
}

NSString *TANREEvidenceCurrentPath(void) {
    return gTANREPath;
}

static NSString *TANREStartEvidence(NSString *name) {
    if (gTANREActive) {
        return [NSString stringWithFormat:
            @"❌ 证据会话已在进行: %@\n先执行 !re evidence end\n", gTANREPath ?: @"unknown"];
    }
    NSString *secretName = TANRESafeName(TANRETrim(name));
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *directory = TANREEvidenceDirectory();
    NSError *directoryError = nil;
    if (![manager createDirectoryAtPath:directory withIntermediateDirectories:YES
                            attributes:nil error:&directoryError]) {
        return [NSString stringWithFormat:@"❌ 无法创建证据目录: %@",
                directoryError.localizedDescription ?: directory];
    }

    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *stem = [NSString stringWithFormat:@"%@-%@",
        [formatter stringFromDate:[NSDate date]], secretName];
    gTANREPath = [directory stringByAppendingPathComponent:
        [stem stringByAppendingString:@".json"]];
    NSUInteger suffix = 2;
    while ([manager fileExistsAtPath:gTANREPath]) {
        gTANREPath = [directory stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@-%lu.json", stem, (unsigned long)suffix++]];
    }
    gTANREDocument = [TANRESessionBase(secretName) mutableCopy];
    gTANREActive = YES;
    gTANREOutputBytes = 0;
    gTANRETruncated = NO;
    NSString *error = nil;
    if (!TANREPersist(&error)) {
        gTANREActive = NO;
        gTANREDocument = nil;
        gTANREPath = nil;
        return [NSString stringWithFormat:@"❌ 证据文件创建失败: %@", error ?: @"unknown"];
    }
    return [NSString stringWithFormat:
        @"✅ 证据会话已开始\n名称: %@\n文件: %@\n"
        @"后续命令的文本输出会写入 JSON；end 后生成完整快照。",
        secretName, gTANREPath];
}

static NSString *TANREEndEvidence(void) {
    if (!gTANREActive) return @"❌ 当前没有活动证据会话";
    NSString *endSummary = [NSString stringWithFormat:
        @"✅ 证据会话已结束\n文件: %@", gTANREPath ?: @"unknown"];
    TANREAppendOutput(endSummary);
    TANREFinishPendingRecord();
    gTANREDocument[@"endedAt"] = TANREISO8601Date(nil);
    gTANREDocument[@"outputBytes"] = @(gTANREOutputBytes);
    gTANREDocument[@"truncated"] = @(gTANRETruncated);
    NSString *error = nil;
    BOOL ok = TANREPersist(&error);
    NSString *path = gTANREPath;
    NSUInteger records = [gTANREDocument[@"records"] count];
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    unsigned long long size = [attributes fileSize];
    gTANREActive = NO;
    gTANRELastPath = path;
    gTANREDocument = nil;
    gTANREPendingRecord = nil;
    gTANREPath = nil;
    if (!ok) return [NSString stringWithFormat:@"❌ 证据会话结束，但最终写入失败: %@", error ?: @"unknown"];
    return [NSString stringWithFormat:
        @"✅ 证据会话已结束\n文件: %@\n记录: %lu\n大小: %llu 字节\n截断: %@",
        path, (unsigned long)records, size, gTANRETruncated ? @"是" : @"否"];
}

static NSString *TANREEvidenceStatus(void) {
    if (!gTANREActive) return @"证据会话: 未开始";
    return [NSString stringWithFormat:
        @"证据会话: 进行中\n文件: %@\n已记录命令: %lu\n已记录输出: %lu 字节\n累计截断: %@",
        gTANREPath ?: @"unknown",
        (unsigned long)[gTANREDocument[@"records"] count] + (gTANREPendingRecord ? 1 : 0),
        (unsigned long)gTANREOutputBytes,
        gTANRETruncated ? @"是" : @"否"];
}

static NSString *TANREJSONLine(NSDictionary *document) {
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:document
        options:NSJSONWritingSortedKeys error:&error];
    if (!data) return [NSString stringWithFormat:
        @"{\"error\":\"%@\"}", (error.localizedDescription ?: @"json encoding failed")];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"{}";
}

static NSString *TANREEvaluateEvidenceTarget(NSArray<NSString *> *tokens,
                                              NSUInteger *consumed,
                                              NSString **error) {
    NSString *path = nil;
    NSUInteger index = 0;
    if (tokens.count && [tokens[0] hasPrefix:@"/"]) {
        path = tokens[0];
        index = 1;
    } else {
        path = gTANRELastPath ?: gTANREPath;
    }
    if (consumed) *consumed = index;
    if (!path.length) {
        if (error) *error = @"没有最近一次 evidence 文件；请指定绝对路径";
        return nil;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = [NSString stringWithFormat:@"evidence 文件不存在: %@", path];
        return nil;
    }
    return path;
}

static NSString *TANREEvidenceStat(NSString *argument) {
    NSArray<NSString *> *tokens = TANRETokens(argument);
    NSUInteger consumed = 0;
    NSString *error = nil;
    NSString *path = TANREEvaluateEvidenceTarget(tokens, &consumed, &error);
    if (!path) return TANREJSONLine(@{ @"error": error ?: @"unknown" });
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    return TANREJSONLine(@{
        @"path": path,
        @"size": @([attributes fileSize]),
        @"modifiedAt": attributes.fileModificationDate
            ? TANREISO8601Date(attributes.fileModificationDate) : [NSNull null],
    });
}

static NSString *TANREEvidenceRead(NSString *argument) {
    NSArray<NSString *> *tokens = TANRETokens(argument);
    NSUInteger consumed = 0;
    NSString *error = nil;
    NSString *path = TANREEvaluateEvidenceTarget(tokens, &consumed, &error);
    if (!path) return TANREJSONLine(@{ @"error": error ?: @"unknown" });
    unsigned long long offset = 0;
    NSUInteger length = 256 * 1024;
    if (tokens.count > consumed) {
        unsigned long long parsed = 0;
        if (TANREParseHex(tokens[consumed], &parsed)) offset = parsed;
    }
    if (tokens.count > consumed + 1) {
        NSString *lengthText = tokens[consumed + 1];
        NSScanner *scanner = [NSScanner scannerWithString:lengthText];
        unsigned long long parsedLength = 0;
        BOOL parsed = [lengthText.lowercaseString hasPrefix:@"0x"]
            ? [scanner scanHexLongLong:&parsedLength]
            : [scanner scanUnsignedLongLong:&parsedLength];
        if (!parsed) {
            return TANREJSONLine(@{
                @"path": path,
                @"error": [NSString stringWithFormat:@"invalid length: %@", lengthText],
            });
        }
        length = (NSUInteger)MIN(MAX(parsedLength, 1ULL),
                                 (unsigned long long)(512 * 1024));
    }
    length = MIN(length, (NSUInteger)(512 * 1024));
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return TANREJSONLine(@{ @"path": path, @"error": @"open failed" });
    @try {
        [handle seekToFileOffset:offset];
        NSData *chunk = [handle readDataOfLength:length] ?: [NSData data];
        unsigned long long fileSize = [[[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:NULL] fileSize];
        return TANREJSONLine(@{
            @"path": path,
            @"offset": @(offset),
            @"length": @(chunk.length),
            @"size": @(fileSize),
            @"eof": @(offset + chunk.length >= fileSize),
            @"encoding": @"base64",
            @"data": [chunk base64EncodedStringWithOptions:0],
        });
    } @catch (NSException *exception) {
        return TANREJSONLine(@{
            @"path": path,
            @"error": exception.reason ?: @"read failed",
        });
    } @finally {
        [handle closeFile];
    }
}

static NSString *TANRECrashEvidence(NSString *argument) {
    NSInteger count = MAX(1, [TANRETrim(argument) integerValue]);
    if (count <= 1) count = 5;
    count = MIN(count, 20);
    NSArray<NSString *> *directories = @[
        @"/var/mobile/Library/Logs/CrashReporter",
        @"/var/mobile/Library/Logs/CrashReporter/Retired",
        @"/Library/Logs/CrashReporter",
    ];
    NSFileManager *manager = [NSFileManager defaultManager];
    NSMutableArray<NSDictionary *> *reports = [NSMutableArray array];
    for (NSString *directory in directories) {
        NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:directory error:NULL];
        for (NSString *name in names) {
            if (![name containsString:@"SpringBoard"] &&
                ![name containsString:@"Jetsam"] &&
                ![name containsString:@"backboardd"]) continue;
            NSString *path = [directory stringByAppendingPathComponent:name];
            NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
            if (!attributes) continue;
            NSData *data = [NSData dataWithContentsOfFile:path
                options:NSDataReadingMappedIfSafe error:NULL];
            NSString *body = nil;
            if (data.length) {
                NSUInteger prefixLength = MIN(data.length, (NSUInteger)128 * 1024);
                body = [[NSString alloc] initWithData:
                    [data subdataWithRange:NSMakeRange(0, prefixLength)]
                    encoding:NSUTF8StringEncoding];
            }
            [reports addObject:@{
                @"path": path,
                @"name": name,
                @"size": @([attributes fileSize]),
                @"modifiedAt": TANREISO8601Date(attributes.fileModificationDate),
                @"layoutSignature": @([body containsString:@"SBRecentAppLayouts"] ||
                    [body containsString:@"RecentAppLayouts"]),
                @"tweakInjectSignature": @([body containsString:@"TweakInject"]),
                @"jetsam": @([name containsString:@"Jetsam"]),
            }];
        }
    }
    [reports sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        return [right[@"modifiedAt"] compare:left[@"modifiedAt"]];
    }];
    if (reports.count > (NSUInteger)count) {
        reports = [[reports subarrayWithRange:NSMakeRange(0, (NSUInteger)count)] mutableCopy];
    }
    BOOL layoutSignature = NO;
    BOOL tweakInjectSignature = NO;
    for (NSDictionary *report in reports) {
        layoutSignature |= [report[@"layoutSignature"] boolValue];
        tweakInjectSignature |= [report[@"tweakInjectSignature"] boolValue];
    }
    return TANREJSONLine(@{
        @"format": @"odebug-re-crash-evidence-v1",
        @"bootSessionID": TANREBootSessionID(),
        @"reports": reports,
        @"layoutSignature": @(layoutSignature),
        @"tweakInjectSignature": @(tweakInjectSignature),
    });
}

static NSString *TANREEvidenceInput(NSString *argument) {
    if (!gTANREActive) return @"❌ 当前没有活动证据会话";
    NSString *value = TANRETrim(argument);
    NSRange equals = [value rangeOfString:@"="];
    if (equals.location == NSNotFound || equals.location == 0) {
        return @"用法: !re evidence input <key>=<value>";
    }
    NSString *key = TANRETrim([value substringToIndex:equals.location]);
    NSString *inputValue = TANRETrim([value substringFromIndex:equals.location + 1]);
    if (!key.length) return @"用法: !re evidence input <key>=<value>";
    NSMutableDictionary *inputs = gTANREDocument[@"inputs"];
    inputs[key] = inputValue;
    NSString *error = nil;
    if (!TANREPersist(&error)) {
        return [NSString stringWithFormat:@"❌ 场景输入写入失败: %@", error ?: @"unknown"];
    }
    return [NSString stringWithFormat:@"✅ input %@=%@", key, inputValue];
}

static NSString *TANREModuleList(NSString *argument) {
    NSArray<NSString *> *parts = TANRETokens(argument);
    NSString *target = nil;
    NSString *filter = @"";
    if (parts.count) {
        NSString *candidate = parts[0].lowercaseString;
        BOOL looksLikeTarget = [candidate isEqualToString:@"springboard"] ||
                               [candidate isEqualToString:@"self"] ||
                               [candidate characterAtIndex:0] == '0' ||
                               (candidate.length && [[NSCharacterSet decimalDigitCharacterSet]
                                   characterIsMember:[candidate characterAtIndex:0]]);
        if (looksLikeTarget) {
            target = parts[0];
            if (parts.count > 1) {
                filter = [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]
                    componentsJoinedByString:@" "];
            }
        } else {
            filter = [parts componentsJoinedByString:@" "];
        }
    }

    if (target && ![target.lowercaseString isEqualToString:@"self"]) {
        NSString *processName = [NSProcessInfo processInfo].processName ?: @"";
        if ([target.lowercaseString isEqualToString:@"springboard"]) {
            if (![processName localizedCaseInsensitiveContainsString:@"SpringBoard"]) {
                return @"❌ 4321 只能在当前进程中取样；远程 SpringBoard 请用 4322 的 !re module springboard";
            }
        } else if ((pid_t)atoi(target.UTF8String) != getpid()) {
            return [NSString stringWithFormat:
                @"❌ 4321 只能读取当前进程 pid=%d；跨进程请用 4322 !re module %@",
                getpid(), target];
        }
    }

    NSMutableString *output = [NSMutableString stringWithFormat:
        @"pid=%d process=%@ modules=%u\n", getpid(),
        [NSProcessInfo processInfo].processName ?: @"unknown", _dyld_image_count()];
    uint32_t shown = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *path = _dyld_get_image_name(i);
        const struct mach_header *header = _dyld_get_image_header(i);
        NSString *module = path ? @(path) : @"unknown";
        if (filter.length && ![module localizedCaseInsensitiveContainsString:filter]) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        [output appendFormat:@"%4u 0x%llx slide=%+lld %@\n",
            i, (unsigned long long)(uintptr_t)header, (long long)slide, module];
        if (++shown >= 1000) {
            [output appendString:@"...(最多显示 1000 个模块)\n"];
            break;
        }
    }
    if (shown == 0) [output appendString:@"(无匹配模块)\n"];
    [output appendFormat:@"显示=%u\n", shown];
    return output;
}

static NSString *TANREClassList(NSString *filter) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return @"运行时没有可枚举类";
    Class __unsafe_unretained *classes =
        (Class __unsafe_unretained *)calloc((size_t)count, sizeof(Class));
    if (!classes) return @"类列表内存分配失败";
    count = objc_getClassList(classes, count);
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int i = 0; i < count; i++) {
        const char *name = class_getName(classes[i]);
        if (!name) continue;
        NSString *className = @(name);
        if (filter.length && ![className localizedCaseInsensitiveContainsString:filter]) continue;
        [names addObject:className];
    }
    free(classes);
    [names sortUsingSelector:@selector(compare:)];
    NSMutableString *output = [NSMutableString stringWithFormat:
        @"pid=%d process=%@ classes=%lu\n", getpid(),
        [NSProcessInfo processInfo].processName ?: @"unknown", (unsigned long)names.count];
    NSUInteger shown = MIN(names.count, (NSUInteger)2000);
    for (NSUInteger i = 0; i < shown; i++) [output appendFormat:@"%@\n", names[i]];
    if (names.count > shown) {
        [output appendFormat:@"...(另有 %lu 个类，请增加过滤词)\n", (unsigned long)(names.count - shown)];
    }
    return output;
}

static NSString *TANRESelectorInfo(NSString *argument) {
    NSArray<NSString *> *parts = TANRETokens(argument);
    if (parts.count != 2) {
        return @"用法: !re selector [-|+] <对象地址|类名> <selector>"
               @"（- 强制实例方法，+ 强制类方法；默认实例优先）";
    }
    NSString *targetArgument = parts[0];
    NSString *requestedKind = @"auto";
    BOOL forceInstance = NO;
    BOOL forceClass = NO;
    if ([targetArgument hasPrefix:@"-"]) {
        requestedKind = @"instance";
        forceInstance = YES;
        targetArgument = [targetArgument substringFromIndex:1];
    } else if ([targetArgument hasPrefix:@"+"]) {
        requestedKind = @"class";
        forceClass = YES;
        targetArgument = [targetArgument substringFromIndex:1];
    }
    if (targetArgument.length == 0) {
        return @"❌ method-kind prefix requires a class or object target";
    }
    BOOL targetIsClass = NO;
    NSString *error = nil;
    id target = TANREResolveTarget(targetArgument, &targetIsClass, &error);
    if (!target) return [NSString stringWithFormat:@"❌ %@", error];
    if (!targetIsClass && forceClass) {
        return @"❌ class-only selector lookup requires a class-name target";
    }

    SEL selector = NSSelectorFromString(parts[1]);
    Class owner = Nil;
    Method method = NULL;
    BOOL matchedClassMethod = NO;
    if (targetIsClass) {
        // A class name is normally used to inspect an instance method, while
        // a + prefix can explicitly force the class method with the same name.
        if (!forceClass) {
            for (Class current = (Class)target; current;
                 current = class_getSuperclass(current)) {
                method = class_getInstanceMethod(current, selector);
                if (method) {
                    owner = current;
                    break;
                }
            }
        }
        if (!method && !forceInstance) {
            for (Class current = (Class)target; current;
                 current = class_getSuperclass(current)) {
                method = class_getClassMethod(current, selector);
                if (method) {
                    owner = current;
                    matchedClassMethod = YES;
                    break;
                }
            }
        }
    } else {
        for (Class current = object_getClass(target); current;
             current = class_getSuperclass(current)) {
            method = class_getInstanceMethod(current, selector);
            if (method) {
                owner = current;
                break;
            }
        }
    }
    if (!method) {
        return [NSString stringWithFormat:
            @"target=%@ kind=%@ requestedKind=%@ methodKind=%@\n"
            @"selector=%@\nfound=no\n",
            targetIsClass ? NSStringFromClass((Class)target) : NSStringFromClass(object_getClass(target)),
            targetIsClass ? @"class" : @"object",
            requestedKind,
            forceClass ? @"class" : (forceInstance ? @"instance" : @"unknown"),
            parts[1]];
    }

    IMP implementation = method_getImplementation(method);
    const char *typeEncoding = method_getTypeEncoding(method);
    Dl_info imageInfo = {0};
    dladdr((const void *)implementation, &imageInfo);
    NSString *image = imageInfo.dli_fname ? @(imageInfo.dli_fname) : @"unknown";
    uintptr_t canonicalImplementation = TANREStripPAC((uintptr_t)implementation);
    uintptr_t imageBase = (uintptr_t)imageInfo.dli_fbase;
    unsigned long long idaOffset = canonicalImplementation >= imageBase
        ? canonicalImplementation - imageBase : 0;
    return [NSString stringWithFormat:
        @"target=%@ kind=%@ requestedKind=%@ methodKind=%@\n"
        @"selector=%@\nfound=yes\nowner=%@\n"
        @"implementation=%p\ncanonicalImplementation=0x%llx\n"
        @"arguments=%u\ntypeEncoding=%@\nimage=%@\n"
        @"loadAddress=0x%llx\nidaOffset=0x%llx\n",
        targetIsClass ? NSStringFromClass((Class)target) : NSStringFromClass(object_getClass(target)),
        targetIsClass ? @"class" : @"object",
        requestedKind,
        matchedClassMethod ? @"class" : @"instance",
        parts[1], NSStringFromClass(owner), implementation,
        (unsigned long long)canonicalImplementation,
        method_getNumberOfArguments(method),
        typeEncoding ? @(typeEncoding) : @"unknown", image,
        (unsigned long long)imageBase, idaOffset];
}

static NSString *TANREInvokeZero(NSString *argument) {
    NSArray<NSString *> *parts = TANRETokens(argument);
    if (parts.count != 2) {
        return @"用法: !re invoke0 <对象地址|类名> <无参数selector>";
    }
    BOOL targetIsClass = NO;
    NSString *error = nil;
    id target = TANREResolveTarget(parts[0], &targetIsClass, &error);
    if (!target) return [NSString stringWithFormat:@"❌ %@", error];
    if ([parts[1] containsString:@":"]) {
        return @"❌ !re invoke0 只接受无参数 selector";
    }

    SEL selector = NSSelectorFromString(parts[1]);
    Class owner = Nil;
    Method method = NULL;
    for (Class current = object_getClass(target); current;
         current = class_getSuperclass(current)) {
        method = class_getInstanceMethod(current, selector);
        if (method) {
            owner = current;
            break;
        }
    }
    NSString *targetName = targetIsClass
        ? NSStringFromClass((Class)target) : NSStringFromClass(object_getClass(target));
    if (!method) {
        return [NSString stringWithFormat:
            @"format=odebug-re-invoke0-v1\n"
            @"target=%@ kind=%@ selector=%@\n"
            @"found=no\ncalled=no\n",
            targetName, targetIsClass ? @"class" : @"object", parts[1]];
    }

    const char *encoding = method_getTypeEncoding(method);
    if (method_getNumberOfArguments(method) != 2 || !encoding || !encoding[0]) {
        return [NSString stringWithFormat:
            @"format=odebug-re-invoke0-v1\n"
            @"target=%@ kind=%@ selector=%@\n"
            @"found=yes\ncalled=no\n"
            @"reason=selector requires arguments or has no type encoding\n",
            targetName, targetIsClass ? @"class" : @"object", parts[1]];
    }

    char returnType = encoding[0];
    NSString *prefix = [NSString stringWithFormat:
        @"format=odebug-re-invoke0-v1\n"
        @"target=%@ kind=%@ selector=%@\n"
        @"found=yes\nowner=%@\nreturnType=%c\n",
        targetName, targetIsClass ? @"class" : @"object", parts[1],
        NSStringFromClass(owner), returnType];
    if (returnType == 'B') {
        BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(target, selector);
        return [prefix stringByAppendingFormat:@"called=yes\nboolValue=%d\n", value ? 1 : 0];
    }
    if (returnType == 'v') {
        ((void (*)(id, SEL))objc_msgSend)(target, selector);
        return [prefix stringByAppendingString:
            @"called=yes\nreturnValue=void\n"];
    }
    return [prefix stringByAppendingString:
        @"called=no\nreason=only BOOL and void no-argument returns are supported; "
        @"method was not invoked\n"];
}

static NSUInteger TANREScalarSize(const char *type) {
    if (!type || !*type) return 0;
    switch (type[0]) {
        case 'c': case 'C': case 'B': return 1;
        case 's': case 'S': return 2;
        case 'i': case 'I': case 'l': case 'L': case 'f': return 4;
        case 'q': case 'Q': case 'd': case '@': case '#': case ':': case '*': return 8;
        default: return 0;
    }
}

static NSString *TANRESnapshotIvar(NSString *argument) {
    NSArray<NSString *> *parts = TANRETokens(argument);
    if (parts.count != 2) return @"用法: !re snapshot <对象地址> <ivar>";
    unsigned long long address = 0;
    if (!TANREParseHex(parts[0], &address) ||
        !TANREReadableAddress((const void *)(uintptr_t)address)) {
        return [NSString stringWithFormat:@"❌ 对象地址不可读: %@", parts[0]];
    }

    Class objectClass = TANREValidatedClassForObjectAddress(address);
    if (objectClass == Nil) {
        return [NSString stringWithFormat:
            @"❌ 对象头无效或生命周期已结束: %@；未执行 Objective-C 读取",
            parts[0]];
    }
    Ivar foundIvar = NULL;
    Class owner = Nil;
    for (Class current = objectClass; current;
         current = class_getSuperclass(current)) {
        Ivar ivar = class_getInstanceVariable(current, parts[1].UTF8String);
        if (ivar) {
            foundIvar = ivar;
            owner = current;
            break;
        }
    }
    if (!foundIvar) {
        return [NSString stringWithFormat:
            @"object=%p class=%@\nivar=%@\nfound=no\n",
            (void *)(uintptr_t)address,
            NSStringFromClass(objectClass),
            parts[1]];
    }

    ptrdiff_t offset = ivar_getOffset(foundIvar);
    const char *type = ivar_getTypeEncoding(foundIvar);
    void *location = (uint8_t *)(uintptr_t)address + offset;
    NSUInteger size = TANREScalarSize(type);
    NSUInteger rawSize = size ?: 32;
    rawSize = MIN(rawSize, (NSUInteger)64);
    NSMutableString *raw = [NSMutableString string];
    unsigned char bytes[64] = {0};
    if (rawSize <= sizeof(bytes) &&
        TANREReadTaskMemory(bytes, (uintptr_t)location, rawSize)) {
        for (NSUInteger i = 0; i < rawSize; i++) {
            [raw appendFormat:@"%02x", bytes[i]];
        }
    } else {
        [raw appendString:@"(不可读)"];
    }

    NSString *valueLine = @"";
    if (type && type[0] == '@') {
        uintptr_t value = 0;
        TANREReadTaskMemory(&value, (uintptr_t)location, sizeof(value));
        if (!value) {
            valueLine = @"objectValue=nil\n";
        } else {
            Class valueClass = TANREValidatedClassForObjectAddress(value);
            if (valueClass == Nil) {
                valueLine = [NSString stringWithFormat:
                    @"objectValue=%p (对象头无效或生命周期已结束)\n",
                    (void *)value];
            } else {
                valueLine = [NSString stringWithFormat:
                    @"objectValue=%p class=%@\n",
                    (void *)value,
                    NSStringFromClass(valueClass)];
            }
        }
    }
    return [NSString stringWithFormat:
        @"object=%p class=%@\nowner=%@\nivar=%@\noffset=%td\ntype=%@\n"
        @"raw=%@\n%@",
        (void *)(uintptr_t)address, NSStringFromClass(objectClass),
        NSStringFromClass(owner),
        parts[1], offset, type ? @(type) : @"unknown", raw, valueLine];
}

typedef struct {
    NSString *filter;
    NSUInteger maxDepth;
    NSUInteger maxNodes;
    BOOL compact;
    BOOL includeConstraints;
} TANREUIOptions;

static TANREUIOptions TANREUIParseOptions(NSString *argument, NSString **error) {
    TANREUIOptions options = {
        .filter = @"",
        .maxDepth = 40,
        .maxNodes = 1500,
        .compact = NO,
        .includeConstraints = YES,
    };
    NSArray<NSString *> *tokens = TANRETokens(argument);
    NSMutableArray<NSString *> *filterParts = [NSMutableArray array];
    for (NSUInteger i = 0; i < tokens.count; i++) {
        NSString *token = tokens[i];
        if ([token isEqualToString:@"--compact"]) {
            options.compact = YES;
        } else if ([token isEqualToString:@"--no-constraints"]) {
            options.includeConstraints = NO;
        } else if ([token isEqualToString:@"--depth"] && i + 1 < tokens.count) {
            options.maxDepth = MIN((NSUInteger)100,
                (NSUInteger)MAX(0, [tokens[++i] integerValue]));
        } else if ([token isEqualToString:@"--max"] && i + 1 < tokens.count) {
            options.maxNodes = MIN((NSUInteger)5000,
                (NSUInteger)MAX(1, [tokens[++i] integerValue]));
        } else if ([token hasPrefix:@"--"]) {
            if (error) *error = [NSString stringWithFormat:@"未知 UI 选项: %@", token];
            return options;
        } else {
            [filterParts addObject:token];
        }
    }
    options.filter = [filterParts componentsJoinedByString:@" "];
    return options;
}

#if TANRE_HAS_UIKIT
static NSString *TANREColorString(UIColor *color) {
    if (!color) return nil;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        return [NSString stringWithFormat:@"%.4f,%.4f,%.4f,%.4f", r, g, b, a];
    }
    return color.description;
}

static NSDictionary *TANREUINode(UIView *view,
                                 TANREUIOptions options,
                                 NSUInteger depth,
                                 BOOL includeAll,
                                 NSUInteger *outputCounter,
                                 NSUInteger *visitedCounter,
                                 BOOL *truncated,
                                 BOOL (^isCancelled)(void)) {
    if (isCancelled && isCancelled()) { *truncated=YES; return nil; }
    if (!view || depth > options.maxDepth) return nil;
    if (*visitedCounter >= 50000 || *outputCounter >= options.maxNodes) {
        *truncated = YES;
        return nil;
    }
    (*visitedCounter)++;
    NSString *className = NSStringFromClass(object_getClass(view));
    BOOL selfMatches = options.filter.length == 0 || includeAll ||
        [className localizedCaseInsensitiveContainsString:options.filter];
    BOOL includeAllChildren = includeAll || selfMatches;
    NSMutableArray<NSDictionary *> *children = [NSMutableArray array];
    for (UIView *child in [view.subviews copy]) {
        if (isCancelled && isCancelled()) { *truncated=YES; break; }
        NSDictionary *childNode = TANREUINode(child, options, depth + 1,
            includeAllChildren, outputCounter, visitedCounter, truncated, isCancelled);
        if (childNode) [children addObject:childNode];
    }
    if (!selfMatches && children.count == 0) return nil;
    if (*outputCounter >= options.maxNodes) {
        *truncated = YES;
        return nil;
    }
    (*outputCounter)++;

    CGRect frame = view.frame;
    CGRect bounds = view.bounds;
    CALayer *layer = view.layer;
    NSMutableDictionary *node = [@{
        @"class": className ?: @"unknown",
        @"frame": @{ @"x": @(frame.origin.x), @"y": @(frame.origin.y),
                     @"width": @(frame.size.width), @"height": @(frame.size.height) },
        @"hidden": @(view.hidden),
        @"alpha": @(view.alpha),
        @"cornerRadius": @(layer.cornerRadius),
        @"subviews": children,
    } mutableCopy];
    if (!options.compact) {
        node[@"address"] = [NSString stringWithFormat:@"%p", view];
        node[@"bounds"] = @{ @"x": @(bounds.origin.x), @"y": @(bounds.origin.y),
                             @"width": @(bounds.size.width), @"height": @(bounds.size.height) };
        node[@"clipsToBounds"] = @(view.clipsToBounds);
        node[@"borderWidth"] = @(layer.borderWidth);
    }
    NSString *background = TANREColorString(view.backgroundColor);
    if (background) node[@"backgroundColor"] = background;
    if (!options.compact && view.superview) {
        node[@"superviewClass"] = NSStringFromClass(object_getClass(view.superview));
    }
    id nextResponder = view.nextResponder;
    if ([nextResponder isKindOfClass:[UIViewController class]]) {
        node[@"viewController"] = NSStringFromClass(object_getClass(nextResponder));
    }
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        node[@"text"] = label.text.length > 300
            ? [[label.text substringToIndex:300] stringByAppendingString:@"..."]
            : (label.text ?: @"");
        node[@"textColor"] = TANREColorString(label.textColor) ?: @"";
        node[@"fontName"] = label.font.fontName ?: @"";
        node[@"fontSize"] = @(label.font.pointSize);
        node[@"numberOfLines"] = @(label.numberOfLines);
    }
    if ([view isKindOfClass:[UIImageView class]]) {
        UIImageView *imageView = (UIImageView *)view;
        node[@"imageSize"] = @{ @"width": @(imageView.image.size.width),
                                @"height": @(imageView.image.size.height) };
    }

    if (options.includeConstraints) {
        NSMutableArray<NSDictionary *> *constraints = [NSMutableArray array];
        for (NSLayoutConstraint *constraint in view.constraints) {
            NSMutableDictionary *item = [@{
                @"firstAttribute": @(constraint.firstAttribute),
                @"relation": @(constraint.relation),
                @"secondAttribute": @(constraint.secondAttribute),
                @"constant": @(constraint.constant),
                @"multiplier": @(constraint.multiplier),
                @"priority": @(constraint.priority),
                @"active": @(constraint.active),
            } mutableCopy];
            if (constraint.identifier.length) item[@"identifier"] = constraint.identifier;
            [constraints addObject:item];
        }
        if (constraints.count || !options.compact) node[@"constraints"] = constraints;
    }
    return node;
}
#endif

static NSString *TANREUIJSON(NSString *argument, BOOL (^isCancelled)(void)) {
    NSString *parseError = nil;
    TANREUIOptions options = TANREUIParseOptions(argument, &parseError);
    if (parseError) return [NSString stringWithFormat:@"❌ %@", parseError];
    (void)options;
#if TANRE_HAS_UIKIT
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        [windows addObjectsFromArray:windowScene.windows];
    }
    // Multi-screen/overlay windows can exist without being present in a
    // connected scene's window array. Merge the application-wide list and
    // deduplicate by object identity so the UI tree includes both surfaces.
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (!window) continue;
        if ([windows indexOfObjectIdenticalTo:window] == NSNotFound) {
            [windows addObject:window];
        }
    }
    NSUInteger outputCounter = 0;
    NSUInteger visitedCounter = 0;
    BOOL truncated = NO;
    NSMutableArray *roots = [NSMutableArray array];
    for (UIWindow *window in windows) {
        if (isCancelled && isCancelled()) { truncated=YES; break; }
        NSDictionary *node = TANREUINode(window, options, 0, NO,
            &outputCounter, &visitedCounter, &truncated, isCancelled);
        if (node) [roots addObject:node];
    }
    NSDictionary *document = @{
        @"format": @"odebug-re-ui-v1",
        @"status": isCancelled && isCancelled() ? @"cancelled" : (truncated ? @"partial" : @"ok"),
        @"mainThread": @(NSThread.isMainThread),
        @"pid": @(getpid()),
        @"process": [NSProcessInfo processInfo].processName ?: @"unknown",
        @"filter": options.filter ?: @"",
        @"options": @{
            @"maxDepth": @(options.maxDepth),
            @"maxNodes": @(options.maxNodes),
            @"compact": @(options.compact),
            @"includeConstraints": @(options.includeConstraints),
        },
        @"nodeCount": @(outputCounter),
        @"visitedCount": @(visitedCounter),
        @"truncated": @(truncated),
        @"roots": roots,
    };
    NSError *error = nil;
    NSJSONWritingOptions writingOptions = NSJSONWritingSortedKeys;
    if (!options.compact) writingOptions |= NSJSONWritingPrettyPrinted;
    NSData *data = [NSJSONSerialization dataWithJSONObject:document
        options:writingOptions error:&error];
    if (!data) return [NSString stringWithFormat:@"❌ UI JSON 编码失败: %@",
                       error.localizedDescription ?: @"unknown"];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"{}";
#else
    return @"!re ui 仅在 iOS UIKit 进程中可用";
#endif
}

static NSString *TANREHelp(void) {
    return @"===== ODebug 复刻取证 !re =====\n"
           @"  !re module [pid|springboard] [过滤]  当前进程模块；4322 可跨进程\n"
           @"  !re settings-image <JSON>           F01 Preferences 进程只读映像回执\n"
           @"  !re springboard-image <JSON>        F02 SpringBoard 进程只读映像回执\n"
           @"  !re windowstate tojb                主线程固定字段窗口快照（无私有 ivar）\n"
           @"  !re windowaction tojb toggle-multiscreen  主线程调用已核原版多屏入口\n"
           @"  !re classes [过滤]                  枚举当前进程 Objective-C 类\n"
           @"  !re class <类名>                    复用 !class 的方法/property 输出\n"
           @"  !re ivars <对象地址> [all] [关键词] 复用 !ivars\n"
           @"  !re vc [类名|top]                   复用 !vc 视图树\n"
           @"  !re selector <对象地址|类名> <sel>  只读方法 owner/IMP/type，不调用\n"
           @"  !re invoke0 <对象地址|类名> <sel>   调用无参数方法并按返回类型显示\n"
           @"  !re snapshot <对象地址> <ivar>      只读一个 ivar 的类型、偏移和原始字节\n"
           @"  !re addr <模块> <0x地址|+0x偏移>   运行时地址与 IDA 偏移互算（含 PAC strip）\n"
           @"  !re cache-symbol <cacheUUID> <offset> 仅查当前进程共享缓存已加载符号元数据\n"
           @"  !re ui [过滤] [--depth N] [--max N] [--compact] [--no-constraints]\n"
           @"  !re frida <模块> <偏移> <selector> 生成待审阅的 Frida Interceptor 脚本\n"
           @"  !re hook|intercept <类名> <sel>     安装 log-only hook（高风险）\n"
           @"  !re unhook <类名> <sel>             恢复单个 hook\n"
           @"  !re trace add <类名> <sel> [--ttl 秒] 调用跟踪：安装可选自动过期 hook\n"
           @"  !re trace list|log [行数]           查看活跃 hook / 调用日志\n"
           @"  !re trace remove <类名> <sel>       恢复单个 hook\n"
           @"  !re trace clear                     恢复全部 hook\n"
           @"  !re ctrace add <模块> <arch> <uuid> <sha256> [--ttl 40] <offset>...\n"
           @"  !re ctrace list|status|log|remove <group>|clear  C 函数探针\n"
           @"  !re mem read <addr> [len]           只读内存\n"
           @"  !re mem patch <addr> <byte>         可撤销单字节补丁（带映射检查和旧值账本）\n"
           @"  !re mem patches|undo <id|all>       查看或恢复内存补丁\n"
           @"  !re evidence begin <名称>           开始记录到 JSON\n"
           @"  !re evidence input <key>=<value>    登记本次差分场景输入\n"
           @"  !re evidence status                 查看证据会话\n"
           @"  !re evidence end                    写完并关闭 JSON\n"
           @"  !re evidence stat [path]            查询 evidence 文件大小\n"
           @"  !re evidence read [path] <offset> <len> 分块读取并返回 base64\n"
           @"  !re evidence crash [count]          关联最近 SpringBoard/Jetsam 崩溃日志\n"
           @"说明: 4321 只观察当前已注入进程；高频调用跟踪不在本命令范围内。";
}

TANREResult TANREHandleCommand(NSString *raw,
                               NSString **response,
                               NSString **rewrittenCommand) {
    if (![raw hasPrefix:@"!re"]) return TANREResultNotHandled;
    NSString *argument = TANRETrim([raw substringFromIndex:3]);
    NSArray<NSString *> *parts = TANRETokens(argument);
    NSString *subcommand = parts.count ? parts[0].lowercaseString : @"";
    NSString *rest = @"";
    if (parts.count > 1) {
        NSRange range = [argument rangeOfString:parts[1]];
        if (range.location != NSNotFound) rest = TANRETrim([argument substringFromIndex:range.location]);
    }

    if (subcommand.length == 0 || [subcommand isEqualToString:@"help"] ||
        [subcommand isEqualToString:@"?"]) {
        if (response) *response = TANREHelp();
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"class"]) {
        if (rewrittenCommand) *rewrittenCommand = [@"!class " stringByAppendingString:rest];
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"ivars"]) {
        if (rewrittenCommand) *rewrittenCommand = [@"!ivars " stringByAppendingString:rest];
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"vc"]) {
        if (rewrittenCommand) *rewrittenCommand = [@"!vc" stringByAppendingString:rest.length ? [@" " stringByAppendingString:rest] : @""];
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"settings-image"]) {
        if (response) *response = TANSettingsImageReceipt(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"springboard-image"]) {
        if (response) *response = TANSpringBoardImageReceipt(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"windowstate"]) {
        if (response) *response = TANWindowStateReceipt(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"windowaction"]) {
        if (response) *response = TANWindowActionReceipt(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"module"]) {
        if (response) *response = TANREModuleList(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"classes"]) {
        if (response) *response = TANREClassList(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"selector"]) {
        if (response) *response = TANRESelectorInfo(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"invoke0"]) {
        if (response) *response = TANREInvokeZero(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"snapshot"]) {
        if (response) *response = TANRESnapshotIvar(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"addr"]) {
        if (response) *response = TANREAddressInfo(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"cache-symbol"]) {
        if (response) *response = TANRECacheSymbol(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"ui"]) {
        // TCP 在后台处理；UIKit 遍历只在主线程执行，排队超时即取消。
#if TANRE_HAS_UIKIT
        if (response) *response = TANEvidenceCaptureOnMain(^NSString *(BOOL (^isCancelled)(void)) {
            if (isCancelled()) return @"FAIL: main-thread-cancelled";
            return TANREUIJSON(rest, isCancelled);
        }, 2.0);
#else
        if (response) *response = TANREUIJSON(rest, nil);
#endif
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"frida"]) {
        if (response) *response = TANREFridaScript(rest);
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"evidence"]) {
        NSString *action = parts.count > 1 ? parts[1].lowercaseString : @"status";
        NSString *name = @"";
        NSString *evidenceArgument = @"";
        if (parts.count > 2) {
            NSRange range = [argument rangeOfString:parts[2]];
            if (range.location != NSNotFound) {
                evidenceArgument = TANRETrim([argument substringFromIndex:range.location]);
                name = evidenceArgument;
            }
        }
        if ([action isEqualToString:@"begin"]) {
            if (response) *response = TANREStartEvidence(name);
        } else if ([action isEqualToString:@"input"]) {
            if (response) *response = TANREEvidenceInput(evidenceArgument);
        } else if ([action isEqualToString:@"end"]) {
            if (response) *response = TANREEndEvidence();
        } else if ([action isEqualToString:@"status"]) {
            if (response) *response = TANREEvidenceStatus();
        } else if ([action isEqualToString:@"stat"]) {
            if (response) *response = TANREEvidenceStat(evidenceArgument);
        } else if ([action isEqualToString:@"read"]) {
            if (response) *response = TANREEvidenceRead(evidenceArgument);
        } else if ([action isEqualToString:@"crash"]) {
            if (response) *response = TANRECrashEvidence(evidenceArgument);
        } else {
            if (response) *response = @"用法: !re evidence begin <名称> | input <key>=<value> | status | end | stat [path] | read [path] <0xoffset> <length> | crash [count]";
        }
        return TANREResultHandled;
    }
    if ([subcommand isEqualToString:@"hook"] || [subcommand isEqualToString:@"intercept"]) {
        if (rewrittenCommand) *rewrittenCommand = [@"!hook " stringByAppendingString:rest];
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"unhook"]) {
        if (rewrittenCommand) *rewrittenCommand = [@"!unhook " stringByAppendingString:rest];
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"hooks"]) {
        if (rewrittenCommand) *rewrittenCommand = [@"!hook list" stringByAppendingString:rest];
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"mem"] || [subcommand isEqualToString:@"memory"]) {
        if (rewrittenCommand) *rewrittenCommand = [@"!mem " stringByAppendingString:rest];
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"trace"]) {
        NSString *traceTail = rest;
        NSRange separator = [traceTail rangeOfString:@" "];
        NSString *action = separator.location == NSNotFound ? traceTail : [traceTail substringToIndex:separator.location];
        NSString *tail = separator.location == NSNotFound ? @"" : TANRETrim([traceTail substringFromIndex:separator.location + 1]);
        if ([action isEqualToString:@"add"]) {
            if (rewrittenCommand) *rewrittenCommand = [@"!hook " stringByAppendingString:tail];
        } else if ([action isEqualToString:@"remove"]) {
            if (rewrittenCommand) *rewrittenCommand = [@"!unhook " stringByAppendingString:tail];
        } else if ([action isEqualToString:@"list"] || [action isEqualToString:@"status"]) {
            if (rewrittenCommand) *rewrittenCommand = @"!hook list";
        } else if ([action isEqualToString:@"log"]) {
            if (rewrittenCommand) *rewrittenCommand = [@"!hook log" stringByAppendingString:tail.length ? [@" " stringByAppendingString:tail] : @""];
        } else if ([action isEqualToString:@"clear"]) {
            if (rewrittenCommand) *rewrittenCommand = @"!hook clear";
        } else {
            if (response) *response = @"用法: !re trace add|remove <类名> <selector> | list | log [行数] | clear";
            return TANREResultHandled;
        }
        return TANREResultRewrite;
    }
    if ([subcommand isEqualToString:@"ctrace"]) {
        if (response) *response = TANFunctionTraceHandleCommandText(rest);
        return TANREResultHandled;
    }
    if (response) {
        *response = [NSString stringWithFormat:@"未知 !re 子命令: %@\n%@", subcommand, TANREHelp()];
    }
    return TANREResultHandled;
}
