/**
 * TANFunctionTrace - 模块内 C 函数入口/返回探针
 *
 * 地址必须同时通过模块路径/索引、架构、LC_UUID、文件 SHA-256 和 image-relative
 * offset 校验。探针只记录调用前后的通用寄存器与浮点寄存器快照，然后把调用
 * 原样交给 substrate 返回的原始 trampoline，不改变参数、返回值或业务分支。
 *
 * 这里刻意不做“裸地址 Hook”。模块卸载、UUID/SHA 变化、部分安装失败、TTL
 * 清理失败或日志游标不确定时，命令返回 FAIL/BLOCKED，保留可追踪的活跃组，
 * 由后续 remove/clear 或 TTL 处理。
 */
#import "TANFunctionTrace.h"

#import <CommonCrypto/CommonDigest.h>
#import <dispatch/dispatch.h>
#import <mach/machine.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#import <fcntl.h>
#import <limits.h>
#import <pthread.h>
#import <mach/mach_time.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <time.h>
#import <unistd.h>

extern void MSHookFunction(void *symbol, void *replace, void **result);

// 每个槽有独立的汇编 trampoline；汇编入口只负责保存/恢复 ABI 寄存器。
extern void TANFunctionTraceArm64Slot0(void);
extern void TANFunctionTraceArm64Slot1(void);
extern void TANFunctionTraceArm64Slot2(void);
extern void TANFunctionTraceArm64Slot3(void);
extern void TANFunctionTraceArm64Slot4(void);
extern void TANFunctionTraceArm64Slot5(void);
extern void TANFunctionTraceArm64Slot6(void);
extern void TANFunctionTraceArm64Slot7(void);
extern void TANFunctionTraceArm64Slot8(void);
extern void TANFunctionTraceArm64Slot9(void);
extern void TANFunctionTraceArm64Slot10(void);
extern void TANFunctionTraceArm64Slot11(void);
extern void TANFunctionTraceArm64Slot12(void);
extern void TANFunctionTraceArm64Slot13(void);
extern void TANFunctionTraceArm64Slot14(void);
extern void TANFunctionTraceArm64Slot15(void);

static void *TANFunctionTraceHookForSlot(NSUInteger index) {
    static void *hooks[] = {
        (void *)TANFunctionTraceArm64Slot0,
        (void *)TANFunctionTraceArm64Slot1,
        (void *)TANFunctionTraceArm64Slot2,
        (void *)TANFunctionTraceArm64Slot3,
        (void *)TANFunctionTraceArm64Slot4,
        (void *)TANFunctionTraceArm64Slot5,
        (void *)TANFunctionTraceArm64Slot6,
        (void *)TANFunctionTraceArm64Slot7,
        (void *)TANFunctionTraceArm64Slot8,
        (void *)TANFunctionTraceArm64Slot9,
        (void *)TANFunctionTraceArm64Slot10,
        (void *)TANFunctionTraceArm64Slot11,
        (void *)TANFunctionTraceArm64Slot12,
        (void *)TANFunctionTraceArm64Slot13,
        (void *)TANFunctionTraceArm64Slot14,
        (void *)TANFunctionTraceArm64Slot15,
    };
    return index < (sizeof(hooks) / sizeof(hooks[0])) ? hooks[index] : NULL;
}

static const NSUInteger TANFunctionTraceMaxSlots = 16;
static const time_t TANFunctionTraceFixedTTL = 40;

typedef struct {
    uintptr_t target;
    void *orig;
    void *hook;
    time_t expiresAt;
    uint64_t sequence;
    int group;
    int inUse;
    int stale;
    uint64_t offset;
    char module[PATH_MAX];
    char arch[16];
    char uuid[40];
    char sha256[65];
} TANFunctionTraceSlot;

static TANFunctionTraceSlot gTANFunctionTraceSlots[16];
static pthread_mutex_t gTANFunctionTraceMutex = PTHREAD_MUTEX_INITIALIZER;
static volatile uint64_t gTANFunctionTraceSequence = 0;
static int gTANFunctionTraceNextGroup = 1;
static off_t gTANFunctionTraceLogOffset = 0;
static __thread int gTANFunctionTraceDepth[16];

static NSArray<NSString *> *TANFunctionTraceAllLogPaths(void) {
    return @[
        @"/var/jb/tmp/ODebugCTrace.log",
        @"/tmp/ODebugCTrace.log",
        @"/var/jb/var/mobile/Documents/ODebugCTrace.log",
        @"/var/mobile/Documents/ODebugCTrace.log",
    ];
}

static void TANFunctionTraceWriteRaw(const char *line) {
    if (line == NULL) return;
    size_t length = strlen(line);
    for (NSString *path in TANFunctionTraceAllLogPaths()) {
        int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd < 0) continue;
        size_t offset = 0;
        while (offset < length) {
            ssize_t written = write(fd, line + offset, length - offset);
            if (written <= 0) break;
            offset += (size_t)written;
        }
        close(fd);
    }
}

static void TANFunctionTraceMarkLogSessionStart(void) {
    gTANFunctionTraceLogOffset = 0;
    for (NSString *path in TANFunctionTraceAllLogPaths()) {
        struct stat status;
        if (stat(path.fileSystemRepresentation, &status) == 0 && S_ISREG(status.st_mode)) {
            gTANFunctionTraceLogOffset = status.st_size;
            return;
        }
    }
}

static NSString *TANFunctionTraceReadLog(NSInteger lines) {
    for (NSString *path in TANFunctionTraceAllLogPaths()) {
        NSFileManager *manager = [NSFileManager defaultManager];
        if (![manager fileExistsAtPath:path]) continue;
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
        if (handle == nil) return [NSString stringWithFormat:@"FAIL: 无法读取 %@", path];
        NSData *data = nil;
        @try {
            unsigned long long size = [handle seekToEndOfFile];
            unsigned long long start =
                gTANFunctionTraceLogOffset > 0 &&
                (unsigned long long)gTANFunctionTraceLogOffset <= size
                    ? (unsigned long long)gTANFunctionTraceLogOffset : 0;
            [handle seekToFileOffset:start];
            data = [handle readDataToEndOfFile];
        } @catch (NSException *exception) {
            [handle closeFile];
            return [NSString stringWithFormat:@"FAIL: %@: %@", path, exception.reason ?: @"read error"];
        }
        [handle closeFile];
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (text == nil) return [NSString stringWithFormat:@"FAIL: %@ 不是 UTF-8", path];
        NSArray<NSString *> *all = [text componentsSeparatedByString:@"\n"];
        if (lines > 0 && all.count > (NSUInteger)lines) {
            all = [all subarrayWithRange:NSMakeRange(all.count - (NSUInteger)lines, (NSUInteger)lines)];
        }
        return [NSString stringWithFormat:@"[%@] sessionOffset=%lld\n%@",
                path, (long long)gTANFunctionTraceLogOffset,
                [all componentsJoinedByString:@"\n"]];
    }
    return @"(无 C trace 日志)";
}

static NSString *TANFunctionTraceUUIDString(const unsigned char bytes[16]) {
    return [NSString stringWithFormat:
        @"%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
        bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11],
        bytes[12], bytes[13], bytes[14], bytes[15]];
}

static BOOL TANFunctionTraceUUIDBytes(NSString *text, unsigned char bytes[16]) {
    NSString *compact = [[text stringByReplacingOccurrencesOfString:@"-" withString:@""]
        uppercaseString];
    if (compact.length != 32) return NO;
    for (NSUInteger i = 0; i < 16; i++) {
        unsigned int value = 0;
        NSString *part = [compact substringWithRange:NSMakeRange(i * 2, 2)];
        NSScanner *scanner = [NSScanner scannerWithString:part];
        if (![scanner scanHexInt:&value] || !scanner.isAtEnd) return NO;
        bytes[i] = (unsigned char)value;
    }
    return YES;
}

static BOOL TANFunctionTraceHexString(NSString *text, NSUInteger length) {
    if (text.length != length) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"0123456789abcdefABCDEF"];
    return [text rangeOfCharacterFromSet:[allowed invertedSet]].location == NSNotFound;
}

static NSString *TANFunctionTraceSHA256ForPath(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return nil;
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    unsigned char buffer[64 * 1024];
    while (1) {
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count > 0) {
            CC_SHA256_Update(&context, buffer, (CC_LONG)count);
        } else if (count == 0) {
            break;
        } else {
            close(fd);
            return nil;
        }
    }
    close(fd);
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    NSMutableString *result = [NSMutableString stringWithCapacity:64];
    for (NSUInteger i = 0; i < sizeof(digest); i++) {
        [result appendFormat:@"%02x", digest[i]];
    }
    return result;
}

static NSString *TANFunctionTraceArchForHeader(const struct mach_header_64 *header) {
    if (header == NULL || header->cputype != CPU_TYPE_ARM64) return @"UNKNOWN";
    uint32_t subtype = header->cpusubtype & ~CPU_SUBTYPE_MASK;
    return subtype == CPU_SUBTYPE_ARM64E ? @"arm64e" : @"arm64";
}

static NSString *TANFunctionTraceImageUUID(const struct mach_header_64 *header) {
    if (header == NULL) return nil;
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    const uint8_t *end = cursor + header->sizeofcmds;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cursor + sizeof(struct load_command) > end) return nil;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command) ||
            cursor + command->cmdsize > end) return nil;
        if (command->cmd == LC_UUID && command->cmdsize >= sizeof(struct uuid_command)) {
            const struct uuid_command *uuid = (const struct uuid_command *)command;
            unsigned char bytes[16];
            memcpy(bytes, uuid->uuid, sizeof(bytes));
            return TANFunctionTraceUUIDString(bytes);
        }
        cursor += command->cmdsize;
    }
    return nil;
}

static uintptr_t TANFunctionTraceTextVMAddr(const struct mach_header_64 *header) {
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    const uint8_t *end = cursor + header->sizeofcmds;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cursor + sizeof(struct load_command) > end) return 0;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command) ||
            cursor + command->cmdsize > end) return 0;
        if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *segment =
                (const struct segment_command_64 *)command;
            if (strncmp(segment->segname, "__TEXT", sizeof(segment->segname)) == 0) {
                return (uintptr_t)segment->vmaddr;
            }
        }
        cursor += command->cmdsize;
    }
    return 0;
}

static BOOL TANFunctionTraceTargetInExecutableSegment(
    const struct mach_header_64 *header, uintptr_t target, uintptr_t base, NSUInteger *imageIndex
) {
    if (header == NULL || target < base) return NO;
    uintptr_t textVMAddr = TANFunctionTraceTextVMAddr(header);
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    const uint8_t *end = cursor + header->sizeofcmds;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cursor + sizeof(struct load_command) > end) return NO;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command) ||
            cursor + command->cmdsize > end) return NO;
        if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *segment =
                (const struct segment_command_64 *)command;
            if (segment->initprot & VM_PROT_EXECUTE) {
                uintptr_t segmentStart = base + ((uintptr_t)segment->vmaddr - textVMAddr);
                uintptr_t segmentEnd = segmentStart + (uintptr_t)segment->vmsize;
                if (target >= segmentStart && target < segmentEnd) {
                    if (imageIndex != NULL) *imageIndex = i;
                    return YES;
                }
            }
        }
        cursor += command->cmdsize;
    }
    return NO;
}

static BOOL TANFunctionTracePathMatches(NSString *query, NSString *path) {
    if ([path isEqualToString:query]) return YES;
    if ([query containsString:@"/"]) return [path hasSuffix:query];
    return [[path lastPathComponent] isEqualToString:query];
}

static BOOL TANFunctionTraceResolveModule(
    NSString *query, NSString *arch, NSString *uuidText, NSString *shaText,
    const struct mach_header_64 **outHeader, NSString **outPath, NSString **error
) {
    if (query.length == 0 || [query containsString:@" "]) {
        if (error) *error = @"模块名不能为空或包含空格";
        return NO;
    }
    if (![arch isEqualToString:@"arm64"] && ![arch isEqualToString:@"arm64e"]) {
        if (error) *error = @"架构只能是 arm64 或 arm64e";
        return NO;
    }
    unsigned char expectedUUID[16];
    if (!TANFunctionTraceUUIDBytes(uuidText, expectedUUID)) {
        if (error) *error = @"UUID 格式无效";
        return NO;
    }
    if (!TANFunctionTraceHexString(shaText, 64)) {
        if (error) *error = @"SHA-256 必须是 64 位十六进制";
        return NO;
    }

    const struct mach_header_64 *matchedHeader = NULL;
    NSString *matchedPath = nil;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *pathC = _dyld_get_image_name(i);
        if (pathC == NULL) continue;
        NSString *path = [NSString stringWithUTF8String:pathC];
        if (!TANFunctionTracePathMatches(query, path)) continue;
        const struct mach_header *raw = _dyld_get_image_header(i);
        if (raw == NULL || raw->magic != MH_MAGIC_64 || raw->cputype != CPU_TYPE_ARM64) continue;
        if (matchedHeader != NULL) {
            if (error) *error = [NSString stringWithFormat:@"模块名不唯一: %@", query];
            return NO;
        }
        matchedHeader = (const struct mach_header_64 *)raw;
        matchedPath = path;
    }
    if (matchedHeader == NULL || matchedPath == nil) {
        if (error) *error = [NSString stringWithFormat:@"未找到模块 %@", query];
        return NO;
    }
    NSString *actualArch = TANFunctionTraceArchForHeader(matchedHeader);
    if (![actualArch isEqualToString:arch]) {
        if (error) *error = [NSString stringWithFormat:@"架构不匹配: expected=%@ actual=%@",
                             arch, actualArch];
        return NO;
    }
    NSString *actualUUID = TANFunctionTraceImageUUID(matchedHeader);
    if (actualUUID == nil || [actualUUID caseInsensitiveCompare:uuidText] != NSOrderedSame) {
        if (error) *error = [NSString stringWithFormat:@"UUID 不匹配: expected=%@ actual=%@",
                             uuidText, actualUUID ?: @"missing"];
        return NO;
    }
    NSString *actualSHA = TANFunctionTraceSHA256ForPath(matchedPath);
    if (actualSHA == nil || [actualSHA caseInsensitiveCompare:shaText] != NSOrderedSame) {
        if (error) *error = [NSString stringWithFormat:@"SHA-256 不匹配: expected=%@ actual=%@",
                             shaText, actualSHA ?: @"unreadable"];
        return NO;
    }
    if (outHeader) *outHeader = matchedHeader;
    if (outPath) *outPath = matchedPath;
    return YES;
}

static BOOL TANFunctionTraceParseOffset(NSString *text, uint64_t *offset) {
    if (text.length < 3 || ![text.lowercaseString hasPrefix:@"0x"]) return NO;
    const char *value = text.UTF8String;
    char *end = NULL;
    errno = 0;
    unsigned long long parsed = strtoull(value, &end, 16);
    if (errno != 0 || end == value || *end != '\0' || parsed == 0) return NO;
    *offset = (uint64_t)parsed;
    return YES;
}

static BOOL TANFunctionTraceEvidenceOffsetAllowed(uint64_t offset) {
    // 首批只准入已归档的 F02/F03 调用链入口。后续地址必须先进入证据清单，
    // 不能因为工具支持任意 offset 就把裸地址当成可 Hook 事实。
    switch (offset) {
        case 0x432F4:
        case 0x41440:
        case 0x43490:
        case 0x415C4:
        case 0x43854:
        case 0x41954:
        case 0x6111C:
        case 0x5DE68:
        case 0x43338:
        case 0x41480:
        case 0x60F70:
        case 0x5DCE4:
        case 0x61084:
        case 0x5DDE4:
            return YES;
        default:
            return NO;
    }
}

@interface TANFunctionTraceSpec : NSObject
@property(nonatomic, copy) NSString *module;
@property(nonatomic, copy) NSString *path;
@property(nonatomic, copy) NSString *arch;
@property(nonatomic, copy) NSString *uuid;
@property(nonatomic, copy) NSString *sha256;
@property(nonatomic, assign) uint64_t offset;
@property(nonatomic, assign) uintptr_t target;
@property(nonatomic, assign) const struct mach_header_64 *header;
@end

@implementation TANFunctionTraceSpec
@end

static NSArray<NSString *> *TANFunctionTraceTokens(NSString *text) {
    NSArray<NSString *> *parts = [text componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
}

static int TANFunctionTraceFreeSlotLocked(void) {
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        if (!gTANFunctionTraceSlots[i].inUse) return (int)i;
    }
    return -1;
}

static int TANFunctionTraceActiveSlotLocked(uintptr_t target) {
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        if (gTANFunctionTraceSlots[i].inUse && gTANFunctionTraceSlots[i].target == target) {
            return (int)i;
        }
    }
    return -1;
}

static int TANFunctionTraceActiveCountLocked(void) {
    int count = 0;
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        if (gTANFunctionTraceSlots[i].inUse) count++;
    }
    return count;
}

static BOOL TANFunctionTraceGroupExistsLocked(int group) {
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        if (gTANFunctionTraceSlots[i].inUse && gTANFunctionTraceSlots[i].group == group) {
            return YES;
        }
    }
    return NO;
}

static void TANFunctionTraceLogRegister(const char *format, ...) {
    char buffer[1024];
    va_list args;
    va_start(args, format);
    vsnprintf(buffer, sizeof(buffer), format, args);
    va_end(args);
    TANFunctionTraceWriteRaw(buffer);
}

static NSString *TANFunctionTraceGroupList(void) {
    pthread_mutex_lock(&gTANFunctionTraceMutex);
    int count = TANFunctionTraceActiveCountLocked();
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[i];
        if (!slot->inUse) continue;
        long long remaining = slot->expiresAt > 0
            ? (long long)MAX(0, slot->expiresAt - time(NULL)) : 0;
        [result appendFormat:
            @"group=%d slot=%lu module=%s arch=%s offset=0x%llx target=0x%llx calls=%llu ttl=%llds%@\n",
            slot->group, (unsigned long)i, slot->module, slot->arch,
            (unsigned long long)slot->offset, (unsigned long long)slot->target,
            (unsigned long long)slot->sequence,
            remaining, slot->stale ? @" STALE" : @""];
    }
    pthread_mutex_unlock(&gTANFunctionTraceMutex);
    return count == 0 ? @"(无活跃 C trace)" : result;
}

static BOOL TANFunctionTraceRestoreSlotLocked(TANFunctionTraceSlot *slot, NSString **error) {
    if (slot == NULL || !slot->inUse) return YES;
    if (slot->orig == NULL) {
        if (error) *error = @"原始 trampoline 缺失";
        return NO;
    }
    void *replaced = NULL;
    MSHookFunction((void *)slot->target, slot->orig, &replaced);
    if (replaced == NULL) {
        if (error) *error = [NSString stringWithFormat:@"恢复 slot=%d 失败", slot->group];
        return NO;
    }
    slot->inUse = 0;
    slot->expiresAt = 0;
    slot->stale = 0;
    return YES;
}

static BOOL TANFunctionTraceRestoreGroup(int group, NSString **error) {
    BOOL okay = YES;
    pthread_mutex_lock(&gTANFunctionTraceMutex);
    NSMutableArray<NSNumber *> *failed = [NSMutableArray array];
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[i];
        if (!slot->inUse || slot->group != group) continue;
        NSString *slotError = nil;
        if (!TANFunctionTraceRestoreSlotLocked(slot, &slotError)) {
            okay = NO;
            [failed addObject:@(i)];
        }
    }
    pthread_mutex_unlock(&gTANFunctionTraceMutex);
    if (!okay) {
        if (error) *error = [NSString stringWithFormat:@"组 %d 未完全恢复，失败槽 %@",
                             group, failed];
        return NO;
    }
    TANFunctionTraceLogRegister("CTRACE_REMOVE group=%d\n", group);
    return YES;
}

static void TANFunctionTraceScheduleExpiry(int group, time_t expiresAt) {
    if (expiresAt <= 0) return;
    time_t now = time(NULL);
    int64_t delay = expiresAt > now ? (int64_t)(expiresAt - now) : 0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        NSString *error = nil;
        if (TANFunctionTraceRestoreGroup(group, &error)) {
            TANFunctionTraceLogRegister("CTRACE_TTL_EXPIRED group=%d expiresAt=%lld\n",
                                        group, (long long)expiresAt);
        } else {
            TANFunctionTraceLogRegister("CTRACE_TTL_CLEANUP_BLOCKED group=%d expiresAt=%lld error=%s\n",
                                        group, (long long)expiresAt,
                                        error.UTF8String ?: "unknown");
        }
    });
}

static NSString *TANFunctionTraceAdd(NSArray<NSString *> *tokens) {
    // 设备端暂不开放 C trace。arm64e 的原 trampoline 可能是 IA/0 签名指针，
    // 当前通用汇编还必须在恢复入口 SP 后保留返回上下文；在 ABI 和设备后端
    // 验证完成前，任何 add 都 fail-closed，避免再次触发 SpringBoard 重启。
    return @"BLOCKED: C trace wrapper ABI unverified";

    if (tokens.count < 5) {
        return @"用法: !re ctrace add <module> <arm64|arm64e> <uuid> <sha256> [--ttl 40] <offset>...";
    }
    NSString *module = tokens[0];
    NSString *arch = tokens[1];
    NSString *uuid = tokens[2];
    NSString *sha = tokens[3].lowercaseString;
    time_t ttl = TANFunctionTraceFixedTTL;
    NSMutableArray<NSString *> *offsets = [NSMutableArray array];
    for (NSUInteger i = 4; i < tokens.count; i++) {
        NSString *token = tokens[i];
        if ([token isEqualToString:@"--ttl"]) {
            if (++i >= tokens.count) return @"FAIL: --ttl 缺少秒数";
            if (tokens[i].integerValue != TANFunctionTraceFixedTTL) {
                return @"FAIL: C trace TTL 固定为 40 秒";
            }
            continue;
        }
        [offsets addObject:token];
    }
    if (offsets.count == 0 || offsets.count > TANFunctionTraceMaxSlots) {
        return @"FAIL: 探针数量必须为 1..16";
    }

    const struct mach_header_64 *header = NULL;
    NSString *imagePath = nil;
    NSString *error = nil;
    if (!TANFunctionTraceResolveModule(module, arch, uuid, sha, &header, &imagePath, &error)) {
        return [NSString stringWithFormat:@"FAIL: %@", error];
    }
    uintptr_t base = (uintptr_t)header;
    NSMutableArray<TANFunctionTraceSpec *> *specs = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seenTargets = [NSMutableSet set];
    for (NSString *offsetText in offsets) {
        uint64_t offset = 0;
        if (!TANFunctionTraceParseOffset(offsetText, &offset)) {
            return [NSString stringWithFormat:@"FAIL: 非法 image-relative offset %@", offsetText];
        }
        if (!TANFunctionTraceEvidenceOffsetAllowed(offset)) {
            return [NSString stringWithFormat:
                @"FAIL: offset %@ 未进入 Wave12 证据 allowlist", offsetText];
        }
        if ((offset & 0x3) != 0) {
            return [NSString stringWithFormat:@"FAIL: offset %@ 不是 4 字节对齐",
                    offsetText];
        }
        uintptr_t target = base + (uintptr_t)offset;
        NSUInteger segmentIndex = 0;
        if (!TANFunctionTraceTargetInExecutableSegment(header, target, base, &segmentIndex)) {
            return [NSString stringWithFormat:@"FAIL: offset %@ 不在可执行段", offsetText];
        }
        NSNumber *key = @((unsigned long long)target);
        if ([seenTargets containsObject:key]) {
            return [NSString stringWithFormat:@"FAIL: 重复 offset %@", offsetText];
        }
        [seenTargets addObject:key];
        TANFunctionTraceSpec *spec = [TANFunctionTraceSpec new];
        spec.module = module;
        spec.path = imagePath;
        spec.arch = arch;
        spec.uuid = uuid.uppercaseString;
        spec.sha256 = sha;
        spec.offset = offset;
        spec.target = target;
        spec.header = header;
        [specs addObject:spec];
    }

    pthread_mutex_lock(&gTANFunctionTraceMutex);
    int freeCount = 0;
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        if (!gTANFunctionTraceSlots[i].inUse) freeCount++;
    }
    if (freeCount < (int)specs.count) {
        pthread_mutex_unlock(&gTANFunctionTraceMutex);
        return @"FAIL: C trace 槽位不足";
    }
    for (TANFunctionTraceSpec *spec in specs) {
        if (TANFunctionTraceActiveSlotLocked(spec.target) >= 0) {
            pthread_mutex_unlock(&gTANFunctionTraceMutex);
            return [NSString stringWithFormat:@"FAIL: 重复注册 target=0x%llx",
                    (unsigned long long)spec.target];
        }
    }
    int group = gTANFunctionTraceNextGroup++;
    if (gTANFunctionTraceNextGroup <= 0) gTANFunctionTraceNextGroup = 1;
    time_t expiresAt = time(NULL) + (time_t)ttl;
    if (TANFunctionTraceActiveCountLocked() == 0) TANFunctionTraceMarkLogSessionStart();

    NSMutableArray<NSNumber *> *installed = [NSMutableArray array];
    NSString *installError = nil;
    for (TANFunctionTraceSpec *spec in specs) {
        int index = TANFunctionTraceFreeSlotLocked();
        if (index < 0) {
            installError = @"安装过程中槽位耗尽";
            break;
        }
        void *hook = TANFunctionTraceHookForSlot((NSUInteger)index);
        void *orig = NULL;
        MSHookFunction((void *)spec.target, hook, &orig);
        if (orig == NULL) {
            installError = [NSString stringWithFormat:@"MSHookFunction 失败 offset=0x%llx",
                            (unsigned long long)spec.offset];
            break;
        }
        TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[index];
        memset(slot, 0, sizeof(*slot));
        slot->target = spec.target;
        slot->orig = orig;
        slot->hook = hook;
        slot->expiresAt = expiresAt;
        slot->group = group;
        slot->offset = spec.offset;
        slot->inUse = 1;
        snprintf(slot->module, sizeof(slot->module), "%s", spec.path.fileSystemRepresentation);
        snprintf(slot->arch, sizeof(slot->arch), "%s", spec.arch.UTF8String);
        snprintf(slot->uuid, sizeof(slot->uuid), "%s", spec.uuid.UTF8String);
        snprintf(slot->sha256, sizeof(slot->sha256), "%s", spec.sha256.UTF8String);
        [installed addObject:@(index)];
    }

    if (installError != nil) {
        // 部分安装必须原子回滚。若回滚失败，保留槽位和组号，禁止谎报“无活跃探针”。
        BOOL rollbackOkay = YES;
        for (NSNumber *number in [installed reverseObjectEnumerator]) {
            TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[number.unsignedIntegerValue];
            NSString *slotError = nil;
            if (!TANFunctionTraceRestoreSlotLocked(slot, &slotError)) rollbackOkay = NO;
        }
        if (rollbackOkay) {
            pthread_mutex_unlock(&gTANFunctionTraceMutex);
            return [NSString stringWithFormat:@"FAIL: %@（已回滚）", installError];
        }
        pthread_mutex_unlock(&gTANFunctionTraceMutex);
        TANFunctionTraceScheduleExpiry(group, expiresAt);
        return [NSString stringWithFormat:
            @"BLOCKED: %@；部分安装回滚失败，activeGroup=%d ttl=40s",
            installError, group];
    }

    for (NSNumber *number in installed) {
        TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[number.unsignedIntegerValue];
        TANFunctionTraceLogRegister(
            "CTRACE_ADD group=%d slot=%d module=%s arch=%s uuid=%s sha256=%s offset=0x%llx target=0x%llx\n",
            group, number.intValue, slot->module, slot->arch, slot->uuid, slot->sha256,
            (unsigned long long)slot->offset, (unsigned long long)slot->target);
    }
    pthread_mutex_unlock(&gTANFunctionTraceMutex);
    TANFunctionTraceScheduleExpiry(group, expiresAt);
    return [NSString stringWithFormat:
        @"OK: C trace group=%d probes=%lu ttl=40s module=%@ arch=%@",
        group, (unsigned long)installed.count, imagePath, arch];
}

static NSString *TANFunctionTraceRemove(NSArray<NSString *> *tokens) {
    if (tokens.count != 1) return @"用法: !re ctrace remove <group>";
    int group = tokens[0].intValue;
    if (group <= 0) return @"FAIL: group 必须为正整数";
    pthread_mutex_lock(&gTANFunctionTraceMutex);
    BOOL exists = TANFunctionTraceGroupExistsLocked(group);
    pthread_mutex_unlock(&gTANFunctionTraceMutex);
    if (!exists) return [NSString stringWithFormat:@"FAIL: C trace group=%d 不活跃", group];
    NSString *error = nil;
    if (!TANFunctionTraceRestoreGroup(group, &error)) {
        return [NSString stringWithFormat:@"FAIL: %@", error];
    }
    return [NSString stringWithFormat:@"OK: 已恢复 C trace group=%d", group];
}

static NSString *TANFunctionTraceClear(void) {
    pthread_mutex_lock(&gTANFunctionTraceMutex);
    int active = TANFunctionTraceActiveCountLocked();
    pthread_mutex_unlock(&gTANFunctionTraceMutex);
    if (active == 0) return @"OK: 已恢复 0 个 C trace";
    pthread_mutex_lock(&gTANFunctionTraceMutex);
    NSMutableArray<NSNumber *> *failed = [NSMutableArray array];
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[i];
        if (!slot->inUse) continue;
        NSString *slotError = nil;
        if (!TANFunctionTraceRestoreSlotLocked(slot, &slotError)) [failed addObject:@(i)];
    }
    pthread_mutex_unlock(&gTANFunctionTraceMutex);
    if (failed.count > 0) {
        return [NSString stringWithFormat:@"FAIL: C trace 清理失败，槽位 %@", failed];
    }
    TANFunctionTraceLogRegister("CTRACE_CLEAR count=%d\n", active);
    return [NSString stringWithFormat:@"OK: 已恢复 %d 个 C trace", active];
}

static NSString *TANFunctionTraceStatus(void) {
    // 只读核对当前模块身份；变化即标记 STALE，不把旧 hook 当成当前证据。
    pthread_mutex_lock(&gTANFunctionTraceMutex);
    for (NSUInteger i = 0; i < TANFunctionTraceMaxSlots; i++) {
        TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[i];
        if (!slot->inUse) continue;
        const struct mach_header_64 *header = NULL;
        NSString *path = nil;
        NSString *error = nil;
        NSString *module = [NSString stringWithUTF8String:slot->module];
        NSString *arch = [NSString stringWithUTF8String:slot->arch];
        NSString *uuid = [NSString stringWithUTF8String:slot->uuid];
        NSString *sha256 = [NSString stringWithUTF8String:slot->sha256];
        if (!TANFunctionTraceResolveModule(module, arch, uuid, sha256,
                                           &header, &path, &error)) {
            slot->stale = 1;
        } else {
            slot->stale = ((uintptr_t)header + (uintptr_t)slot->offset != slot->target);
        }
    }
    pthread_mutex_unlock(&gTANFunctionTraceMutex);
    return TANFunctionTraceGroupList();
}

NSString *TANFunctionTraceHandleCommandText(NSString *rest) {
    @try {
        NSArray<NSString *> *tokens = TANFunctionTraceTokens(rest ?: @"");
        if (tokens.count == 0) {
            return @"用法: !re ctrace add|list|status|log|remove|clear ...";
        }
        NSString *action = tokens[0];
        NSArray<NSString *> *arguments = tokens.count > 1
            ? [tokens subarrayWithRange:NSMakeRange(1, tokens.count - 1)] : @[];
        if ([action isEqualToString:@"add"]) return TANFunctionTraceAdd(arguments);
        if ([action isEqualToString:@"remove"]) return TANFunctionTraceRemove(arguments);
        if ([action isEqualToString:@"clear"]) {
            return arguments.count == 0 ? TANFunctionTraceClear() : @"FAIL: clear 不接受参数";
        }
        if ([action isEqualToString:@"list"]) {
            return arguments.count == 0 ? TANFunctionTraceGroupList() : @"FAIL: list 不接受参数";
        }
        if ([action isEqualToString:@"status"]) {
            return arguments.count == 0 ? TANFunctionTraceStatus() : @"FAIL: status 不接受参数";
        }
        if ([action isEqualToString:@"log"]) {
            NSInteger lines = arguments.count == 0 ? 500 : arguments[0].integerValue;
            if (lines <= 0) return @"FAIL: log 行数必须为正整数";
            return TANFunctionTraceReadLog(lines);
        }
        return @"用法: !re ctrace add|list|status|log|remove|clear ...";
    } @catch (NSException *exception) {
        return [NSString stringWithFormat:@"FAIL: C trace 异常: %@", exception.reason ?: @"unknown"];
    }
}

// 汇编 trampoline 调用：进入/离开时只读快照。返回入口保留原始 trampoline。
void TANFunctionTraceEnter(uint64_t index, const uint64_t *x, const uint64_t *q, uint64_t caller) {
    uint64_t traceTick = mach_absolute_time();
    uint64_t traceThread = 0;
    pthread_threadid_np(NULL, &traceThread);
    mach_timebase_info_data_t traceBase = {0};
    mach_timebase_info(&traceBase);
    if (index >= TANFunctionTraceMaxSlots) return;
    if (gTANFunctionTraceDepth[index]++ > 0) return; // 嵌套同函数只记录外层调用
    TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[index];
    if (!slot->inUse) {
        gTANFunctionTraceDepth[index] = 0;
        return;
    }
    uint64_t sequence = __sync_add_and_fetch(&gTANFunctionTraceSequence, 1);
    slot->sequence = sequence;
    char line[1024];
    snprintf(line, sizeof(line),
        "[TANCtrace] seq=%llu event=enter slot=%llu group=%d target=0x%llx offset=0x%llx "
        "tick=%llu tid=%llu timebase_numer=%u timebase_denom=%u "
        "caller=0x%llx x0=0x%llx x1=0x%llx x2=0x%llx x3=0x%llx "
        "x4=0x%llx x5=0x%llx x6=0x%llx x7=0x%llx x8=0x%llx "
        "q0=%016llx%016llx q1=%016llx%016llx\n",
        (unsigned long long)sequence, (unsigned long long)index, slot->group,
        (unsigned long long)slot->target, (unsigned long long)slot->offset,
        (unsigned long long)traceTick, (unsigned long long)traceThread,
        traceBase.numer, traceBase.denom,
        (unsigned long long)caller,
        (unsigned long long)x[0], (unsigned long long)x[1],
        (unsigned long long)x[2], (unsigned long long)x[3],
        (unsigned long long)x[4], (unsigned long long)x[5],
        (unsigned long long)x[6], (unsigned long long)x[7],
        (unsigned long long)x[8], (unsigned long long)q[0],
        (unsigned long long)q[1], (unsigned long long)q[2],
        (unsigned long long)q[3]);
    TANFunctionTraceWriteRaw(line);
}

void TANFunctionTraceLeave(uint64_t index, const uint64_t *x, const uint64_t *q) {
    uint64_t traceTick = mach_absolute_time();
    uint64_t traceThread = 0;
    pthread_threadid_np(NULL, &traceThread);
    mach_timebase_info_data_t traceBase = {0};
    mach_timebase_info(&traceBase);
    if (index >= TANFunctionTraceMaxSlots) return;
    if (gTANFunctionTraceDepth[index] <= 0) return;
    if (--gTANFunctionTraceDepth[index] > 0) return;
    TANFunctionTraceSlot *slot = &gTANFunctionTraceSlots[index];
    if (!slot->inUse) return;
    uint64_t sequence = __sync_add_and_fetch(&gTANFunctionTraceSequence, 1);
    char line[1024];
    snprintf(line, sizeof(line),
        "[TANCtrace] seq=%llu event=leave slot=%llu group=%d target=0x%llx offset=0x%llx "
        "tick=%llu tid=%llu timebase_numer=%u timebase_denom=%u "
        "x0=0x%llx x1=0x%llx x2=0x%llx x3=0x%llx x4=0x%llx x5=0x%llx "
        "x6=0x%llx x7=0x%llx x8=0x%llx q0=%016llx%016llx q1=%016llx%016llx\n",
        (unsigned long long)sequence, (unsigned long long)index, slot->group,
        (unsigned long long)slot->target, (unsigned long long)slot->offset,
        (unsigned long long)traceTick, (unsigned long long)traceThread,
        traceBase.numer, traceBase.denom,
        (unsigned long long)x[0], (unsigned long long)x[1],
        (unsigned long long)x[2], (unsigned long long)x[3],
        (unsigned long long)x[4], (unsigned long long)x[5],
        (unsigned long long)x[6], (unsigned long long)x[7],
        (unsigned long long)x[8], (unsigned long long)q[0],
        (unsigned long long)q[1], (unsigned long long)q[2],
        (unsigned long long)q[3]);
    TANFunctionTraceWriteRaw(line);
}

void *TANFunctionTraceOrig(uint64_t index) {
    return index < TANFunctionTraceMaxSlots ? gTANFunctionTraceSlots[index].orig : NULL;
}
