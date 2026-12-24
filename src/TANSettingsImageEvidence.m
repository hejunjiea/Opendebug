#import "TANSettingsImageEvidence.h"

#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>

static const size_t TANSettingsMaxImageBytes = 64 * 1024 * 1024;

// 当前进程映像表，记录地址用于比较两次采样，回执只公开路径。
static NSDictionary<NSString *, NSNumber *> *TANSettingsInventory(void) {
    uint32_t count = _dyld_image_count();
    if (!count) return nil;
    NSMutableDictionary *images = [NSMutableDictionary dictionaryWithCapacity:count];
    for (uint32_t index = 0; index < count; index++) {
        const char *name = _dyld_get_image_name(index);
        const struct mach_header *header = _dyld_get_image_header(index);
        NSString *path = name ? [NSString stringWithUTF8String:name] : nil;
        if (!path.isAbsolutePath || !header) return nil;
        path = path.stringByStandardizingPath;
        if ([path hasPrefix:@"/private/var/"]) path = [path substringFromIndex:8];
        if (images[path]) return nil;
        images[path] = @((uintptr_t)header);
    }
    return _dyld_image_count() == count ? images : nil;
}

static NSString *TANSettingsSHA256(NSData *data) {
    if (!data.length) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop
    NSMutableString *hex = [NSMutableString stringWithCapacity:sizeof(digest) * 2];
    for (size_t index = 0; index < sizeof(digest); index++) [hex appendFormat:@"%02x", digest[index]];
    return hex;
}

static BOOL TANSettingsSameFile(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
           a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
           a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
           a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
           a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec;
}

static NSString *TANSettingsFileHash(NSString *path) {
    const char *name = path.fileSystemRepresentation;
    int fd = open(name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat initial = {0}, end = {0}, named = {0};
    NSMutableData *bytes = nil;
    if (fstat(fd, &initial) == 0 && S_ISREG(initial.st_mode) &&
        initial.st_size > 0 && (uint64_t)initial.st_size <= TANSettingsMaxImageBytes) {
        bytes = [NSMutableData dataWithLength:(NSUInteger)initial.st_size];
        size_t offset = 0;
        while (offset < bytes.length) {
            ssize_t count = read(fd, (char *)bytes.mutableBytes + offset, bytes.length - offset);
            if (count <= 0) { bytes = nil; break; }
            offset += (size_t)count;
        }
        if (fstat(fd, &end) != 0 || lstat(name, &named) != 0 ||
            !TANSettingsSameFile(initial, end) || !TANSettingsSameFile(initial, named)) bytes = nil;
    }
    close(fd);
    return TANSettingsSHA256(bytes);
}

static BOOL TANSettingsReadSelf(vm_address_t address, void *buffer, size_t size) {
    vm_size_t copied = 0;
    return vm_read_overwrite(mach_task_self(), address, size,
        (vm_address_t)(uintptr_t)buffer, &copied) == KERN_SUCCESS && copied == size;
}

// 哈希范围为映射中从 Mach-O header 起的 __TEXT.filesize 字节。
static NSString *TANSettingsMappedTextHash(vm_address_t address, NSString **uuidOut) {
    struct mach_header_64 header;
    if (!TANSettingsReadSelf(address, &header, sizeof(header)) || header.magic != MH_MAGIC_64 ||
        !header.sizeofcmds || header.sizeofcmds > 1024 * 1024) return nil;
    NSMutableData *commands = [NSMutableData dataWithLength:header.sizeofcmds];
    if (!TANSettingsReadSelf(address + sizeof(header), commands.mutableBytes, commands.length)) return nil;
    const uint8_t *cursor = commands.bytes;
    size_t remaining = commands.length;
    uint64_t length = 0;
    NSString *uuid = nil;
    for (uint32_t index = 0; index < header.ncmds; index++) {
        if (remaining < sizeof(struct load_command)) return nil;
        struct load_command command;
        memcpy(&command, cursor, sizeof(command));
        if (command.cmdsize < sizeof(command) || command.cmdsize > remaining) return nil;
        if (command.cmd == LC_SEGMENT_64 && command.cmdsize >= sizeof(struct segment_command_64)) {
            struct segment_command_64 segment;
            memcpy(&segment, cursor, sizeof(segment));
            if (strncmp(segment.segname, "__TEXT", sizeof(segment.segname)) == 0) {
                if (length || segment.fileoff != 0 || segment.filesize > segment.vmsize ||
                    segment.filesize < sizeof(header) + header.sizeofcmds ||
                    segment.filesize > TANSettingsMaxImageBytes) return nil;
                length = segment.filesize;
            }
        }
        if (uuidOut && command.cmd == LC_UUID) {
            struct uuid_command record;
            if (uuid || command.cmdsize != sizeof(record)) return nil;
            memcpy(&record, cursor, sizeof(record));
            uuid = [[NSUUID alloc] initWithUUIDBytes:record.uuid].UUIDString;
        }
        cursor += command.cmdsize;
        remaining -= command.cmdsize;
    }
    if (!length || remaining || (uuidOut && !uuid)) return nil;
    if (uuidOut) *uuidOut = uuid;
    NSMutableData *bytes = [NSMutableData dataWithLength:(NSUInteger)length];
    return TANSettingsReadSelf(address, bytes.mutableBytes, bytes.length)
        ? TANSettingsSHA256(bytes) : nil;
}

static NSDictionary *TANSettingsError(NSString *code) {
    return @{@"error": code};
}

static NSDictionary *TANCaptureImageReceipt(NSDictionary *request, NSString *boot, BOOL springBoard) {
    NSString *role = request[@"role"];
    NSDictionary<NSString *, NSNumber *> *before = TANSettingsInventory();
    if (!before) return TANSettingsError(@"incomplete-inventory");
    BOOL original = [role isEqualToString:@"original"];
    NSString *expectedBundle = original ? @"TrollOpenJBPrefs.bundle" : @"TOJBReplicaPrefs.bundle";
    NSString *expectedMain = original ? @"TrollOpenJB.dylib" : @"TrollOpenJBReplica.dylib";
    NSArray *oppositeModules = original ?
        @[@"TrollOpenJBReplica.dylib", @"TrollOpenKeyboardReplica.dylib", @"TrollOpenCameraReplica.dylib"] :
        @[@"TrollOpenJB.dylib", @"TrollOpenKeyboard.dylib", @"TrollOpenCamera.dylib", @"AATrollOpenUnlock.dylib"];
    NSString *target = nil;
    for (NSString *path in before) {
        NSString *name = path.lastPathComponent;
        if (springBoard) {
            if ([oppositeModules containsObject:name]) return TANSettingsError(@"other-image-present");
            if (![name isEqualToString:expectedMain]) continue;
        } else {
            if (![name isEqualToString:@"TrollOpenJBPrefs"]) continue;
            if (![path.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:expectedBundle])
                return TANSettingsError(@"other-image-present");
        }
        if (target) return TANSettingsError(@"multiple-expected-images");
        target = path;
    }
    if (!target) return TANSettingsError(@"expected-image-missing");
    vm_address_t address = before[target].unsignedLongLongValue;
    NSString *uuid = nil;
    NSString *mapped = TANSettingsMappedTextHash(address, springBoard ? &uuid : NULL);
    NSString *file = TANSettingsFileHash(target);
    if (!mapped || !file) return TANSettingsError(@"hash-unavailable");
    if (![before isEqualToDictionary:TANSettingsInventory()]) return TANSettingsError(@"inventory-changed");
    if (![mapped isEqualToString:TANSettingsMappedTextHash(address, NULL)] ||
        ![before isEqualToDictionary:TANSettingsInventory()]) return TANSettingsError(@"mapping-changed");

    NSMutableArray *images = [NSMutableArray arrayWithCapacity:before.count];
    for (NSString *path in [before.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSMutableDictionary *image = [@{@"path": path} mutableCopy];
        if ([path isEqualToString:target]) {
            image[springBoard ? @"loadedFileSha256" : @"loadedPrefsSha256"] = file;
            if (springBoard) image[@"uuid"] = uuid;
            image[@"runtimeImageSha256"] = mapped;
        }
        [images addObject:image];
    }
    NSString *pidKey = springBoard ? @"SpringBoardPID" : @"PreferencesPID";
    NSMutableDictionary *receipt = [@{@"role": role, @"runID": request[@"runID"],
        @"deviceID": request[@"deviceID"], @"bootSessionID": boot, pidKey: @(getpid())} mutableCopy];
    NSMutableDictionary *sample = [receipt mutableCopy];
    sample[@"images"] = images;
    if (springBoard) sample[@"imageCount"] = @(before.count);
    sample[@"complete"] = @YES;
    sample[@"runtimeHashScope"] = @"mapped-mach-o-text-filesize-v1";
    sample[@"sampledAtUptime"] = @(NSProcessInfo.processInfo.systemUptime);
    receipt[@"schema"] = springBoard ? @"odebug-springboard-image-identity-v1" : @"odebug-settings-image-identity-v1";
    receipt[@"source"] = @"application-self-diagnostic";
    receipt[@"imageSample"] = sample;
    return receipt;
}

static NSDictionary *TANSettingsCapture(NSDictionary *request, NSString *boot) {
    return TANCaptureImageReceipt(request, boot, NO);
}

static NSDictionary *TANSpringBoardCapture(NSDictionary *request, NSString *boot) {
    return TANCaptureImageReceipt(request, boot, YES);
}

static NSString *TANImageReceipt(NSString *requestJSON, BOOL springBoard) {
    NSDictionary *result = nil;
    NSString *bundle = springBoard ? @"com.apple.springboard" : @"com.apple.Preferences";
    NSString *process = springBoard ? @"SpringBoard" : @"Preferences";
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:bundle] ||
        ![NSProcessInfo.processInfo.processName isEqualToString:process]) {
        result = TANSettingsError(@"wrong-process");
    } else {
        NSData *data = [requestJSON dataUsingEncoding:NSUTF8StringEncoding];
        id request = data.length && data.length <= 2048
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        BOOL valid = [request isKindOfClass:NSDictionary.class];
        for (NSString *key in @[@"role", @"runID", @"deviceID"]) {
            if (!valid) break;
            id value = request[key];
            valid = [value isKindOfClass:NSString.class] && [value length] > 0 && [value length] <= 128 &&
                [value rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound &&
                ![[value uppercaseString] isEqualToString:@"UNKNOWN"];
        }
        if (!valid || ![@[@"original", @"candidate"] containsObject:request[@"role"]]) {
            result = TANSettingsError(@"invalid-request");
        } else {
            char rawBoot[64] = {0};
            size_t size = sizeof(rawBoot);
            NSString *boot = sysctlbyname("kern.bootsessionuuid", rawBoot, &size, NULL, 0) == 0 &&
                size > 0 && size <= sizeof(rawBoot) && rawBoot[size - 1] == '\0'
                ? [NSString stringWithUTF8String:rawBoot] : nil;
            result = [[NSUUID alloc] initWithUUIDString:boot ?: @""]
                ? (springBoard ? TANSpringBoardCapture(request, boot) : TANSettingsCapture(request, boot))
                : TANSettingsError(@"boot-session-unavailable");
        }
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:NULL];
    return json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"{\"error\":\"json-encoding\"}";
}


NSString *TANSettingsImageReceipt(NSString *requestJSON) {
    return TANImageReceipt(requestJSON, NO);
}

NSString *TANSpringBoardImageReceipt(NSString *requestJSON) {
    return TANImageReceipt(requestJSON, YES);
}
