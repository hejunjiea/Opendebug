// ODDaemonCapabilities.m — odebugd 旧控制台能力登记（1b：薄壳，不改变旧命令路径）
#import "ODDaemonInternal.h"
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#include <sys/mount.h>

static NSString *ODDaemonJSONText(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
}

static NSString *ODCapArg(NSDictionary<NSString *, id> *p, NSString *key) {
    id v = p[key];
    if (!v) return @"";
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    return [v description];
}

/// 调用现有 daemon 分发并包装输出；命令实现仍只有 odebugd 这一份。
static ODResult *ODDaemonCommand(NSString *raw) {
    if (raw.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"缺少命令"];
    NSString *out = dispatchCommand(raw) ?: @"";
    NSString *trimmed = [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL failed = [trimmed hasPrefix:@"用法:"] || [trimmed hasPrefix:@"❌"] || [trimmed hasPrefix:@"未知命令"];
    if (failed) {
        return [ODResult error:ODCodeFailed message:trimmed payload:@{@"output": out}];
    }
    return [ODResult okWithPayload:@{@"output": out} message:trimmed];
}

static NSString *ODDaemonLegacyParser(NSArray<NSString *> *args, ODRequest *req) {
    (void)req;
    NSString *raw = args.count == 1 ? args.firstObject : [args componentsJoinedByString:@" "];
    return dispatchCommand(raw);
}

static ODResult *ODCap_debug_safe_mode(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!safe"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_layout(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!layout"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_userspace_reboot(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!ureboot"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_list_processes(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!ps"];
    if (p[@"filter"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"filter")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_read_text_file(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!cat %@", ODCapArg(p, @"path")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_plist(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!plist read %@", ODCapArg(p, @"path")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_auto_inject(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!auto"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_inject(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!inject %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_exec_probe(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!exec %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_window_probe(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!win %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_hijack(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!hj %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_frida_dlopen(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!fd %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_direct_dlopen(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!dld %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_call(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!call %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_pthread_dlopen(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!pth %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_rx_test(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!rx %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_spawn(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!spawn %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_notify(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!notify %@", ODCapArg(p, @"name")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_file_put_begin(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!putb %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_file_put_end(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!pute"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_install_deb(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!dpkg %@", ODCapArg(p, @"path")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_restart(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!restart"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_images(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!imgs"];
    if (p[@"filter"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"filter")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_re(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!re"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_rescue(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!rescue"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_replica(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!replica"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_sym(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!sym %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_task_probe(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!tp %@", ODCapArg(p, @"pid")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_get_device_info(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    BOOL debug = [p[@"debug"] isKindOfClass:[NSNumber class]] && [p[@"debug"] boolValue];
    struct utsname u;
    uname(&u);
    char machine[128] = {0};
    size_t machineSize = sizeof(machine);
    if (sysctlbyname("hw.machine", machine, &machineSize, NULL, 0) != 0) {
        strlcpy(machine, u.machine, sizeof(machine));
    }
    NSDictionary *systemVersion =
        [NSDictionary dictionaryWithContentsOfFile:@"/System/Library/CoreServices/SystemVersion.plist"];
    NSString *iosVersion = systemVersion[@"ProductVersion"];
    if (iosVersion.length == 0) iosVersion = [[NSProcessInfo processInfo] operatingSystemVersionString];
    NSString *build = systemVersion[@"ProductBuildVersion"] ?: @"";
    uint64_t totalMemory = 0;
    size_t memorySize = sizeof(totalMemory);
    sysctlbyname("hw.memsize", &totalMemory, &memorySize, NULL, 0);
    uint64_t freeMemory = 0;
    vm_statistics64_data_t stats;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&stats, &count) == KERN_SUCCESS) {
        freeMemory = (uint64_t)(stats.free_count + stats.inactive_count) * (uint64_t)sysconf(_SC_PAGESIZE);
    }
    struct statfs fs;
    uint64_t totalDisk = 0, freeDisk = 0;
    if (statfs("/", &fs) == 0) {
        totalDisk = (uint64_t)fs.f_blocks * (uint64_t)fs.f_bsize;
        freeDisk = (uint64_t)fs.f_bavail * (uint64_t)fs.f_bsize;
    }
    NSString *jailbreakType = @"unknown";
    if ([gJbroot containsString:@".jbroot-"]) jailbreakType = @"roothide";
    else if ([gJbroot hasPrefix:@"/var/jb"]) jailbreakType = @"rootless";

    NSString *model = [NSString stringWithUTF8String:machine] ?: @"";
    NSString *machineName = [NSString stringWithUTF8String:u.machine] ?: @"";
    NSString *systemName = [NSString stringWithUTF8String:u.sysname] ?: @"";
    NSString *kernel = [NSString stringWithUTF8String:u.release] ?: @"";
    NSMutableDictionary *info = [@{
        @"model": model,
        @"machine": machineName,
        @"system": systemName,
        @"kernel": kernel,
        @"ios_version": iosVersion ?: @"",
        @"build": build,
        @"process": @{
            @"pid": @(getpid()),
            @"uid": @(getuid()),
            @"euid": @(geteuid()),
            @"version": gVersion ?: @"",
        },
        @"jailbreak_type": jailbreakType,
        @"jailbreak_root": gJbroot ?: @"",
        @"memory": @{
            @"total": @(totalMemory),
            @"free": @(freeMemory),
        },
        @"storage": @{
            @"total": @(totalDisk),
            @"free": @(freeDisk),
            @"path": @"/",
        },
    } mutableCopy];
    NSData *bootData = nil;
    id battery = nil;
    void *ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (ioKit) {
        CFTypeRef (*copyInfo)(void) = dlsym(ioKit, "IOPSCopyPowerSourcesInfo");
        CFArrayRef (*copyList)(CFTypeRef) = dlsym(ioKit, "IOPSCopyPowerSourcesList");
        CFDictionaryRef (*description)(CFTypeRef, CFTypeRef) =
            dlsym(ioKit, "IOPSGetPowerSourceDescription");
        if (copyInfo && copyList && description) {
            CFTypeRef blob = copyInfo();
            CFArrayRef list = blob ? copyList(blob) : NULL;
            if (list && CFArrayGetCount(list) > 0) {
                CFDictionaryRef power = description(blob, CFArrayGetValueAtIndex(list, 0));
                if (power) {
                    CFNumberRef current = CFDictionaryGetValue(power, CFSTR("Current Capacity"));
                    CFNumberRef maximum = CFDictionaryGetValue(power, CFSTR("Max Capacity"));
                    CFBooleanRef charging = CFDictionaryGetValue(power, CFSTR("Is Charging"));
                    double currentValue = 0, maximumValue = 0;
                    if (current && maximum &&
                        CFNumberGetValue(current, kCFNumberDoubleType, &currentValue) &&
                        CFNumberGetValue(maximum, kCFNumberDoubleType, &maximumValue) && maximumValue > 0) {
                        battery = @{
                            @"level": @(MAX(0.0, MIN(1.0, currentValue / maximumValue))),
                            @"charging": @(charging == kCFBooleanTrue),
                        };
                    }
                }
            }
            if (list) CFRelease(list);
            if (blob) CFRelease(blob);
        }
        dlclose(ioKit);
    }
    if (!battery) battery = @{@"level": [NSNull null], @"charging": [NSNull null]};
    info[@"battery"] = battery;
    if (debug) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *root = gJbroot ?: @"/";
        NSArray<NSString *> *helperPaths = @[
            [root stringByAppendingPathComponent:@"usr/libexec/odebug_rescue_launcher"],
            [root stringByAppendingPathComponent:@"usr/bin/odebugd"],
        ];
        NSMutableDictionary *helpers = [NSMutableDictionary dictionary];
        for (NSString *path in helperPaths) {
            helpers[path] = @{
                @"exists": @([fm fileExistsAtPath:path]),
                @"executable": @([fm isExecutableFileAtPath:path]),
            };
        }
        info[@"debug"] = @{@"helpers": helpers};
    }
    (void)bootData;
    return [ODResult okWithPayload:info message:ODDaemonJSONText(info)];
}

typedef float (*ODBrightnessGetFunc)(void);
typedef void (*ODBrightnessSetFunc)(float brightness, Boolean commit);

static void ODDaemonLoadBrightnessSymbols(ODBrightnessGetFunc *outGet, ODBrightnessSetFunc *outSet) {
    static dispatch_once_t onceToken;
    static ODBrightnessGetFunc getFunc = NULL;
    static ODBrightnessSetFunc setFunc = NULL;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
        if (!handle) handle = RTLD_DEFAULT;
        getFunc = (ODBrightnessGetFunc)dlsym(handle, "BKSDisplayBrightnessGetCurrent");
        if (!getFunc) getFunc = (ODBrightnessGetFunc)dlsym(handle, "PSBKSDisplayBrightnessGetCurrent");
        setFunc = (ODBrightnessSetFunc)dlsym(handle, "BKSDisplayBrightnessSet");
        if (!setFunc) setFunc = (ODBrightnessSetFunc)dlsym(handle, "PSBKSDisplayBrightnessSet");
    });
    if (outGet) *outGet = getFunc;
    if (outSet) *outSet = setFunc;
}

static ODResult *ODCap_get_brightness(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)p; (void)req;
    ODBrightnessGetFunc getFunc = NULL;
    ODDaemonLoadBrightnessSymbols(&getFunc, NULL);
    if (!getFunc) return [ODResult error:ODCodeUnavailable message:@"BackBoard brightness API unavailable"];
    float value = getFunc();
    if (!isfinite(value)) return [ODResult error:ODCodeFailed message:@"Brightness value is not finite"];
    value = MAX(0.0f, MIN(1.0f, value));
    NSDictionary *payload = @{@"brightness": @(value)};
    return [ODResult okWithPayload:payload message:ODDaemonJSONText(payload)];
}

static ODResult *ODCap_set_brightness(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    id value = p[@"level"];
    if (![value isKindOfClass:[NSNumber class]]) {
        return [ODResult error:ODCodeInvalidArgument message:@"level 必须是数字"];
    }
    double level = [(NSNumber *)value doubleValue];
    if (!isfinite(level)) return [ODResult error:ODCodeInvalidArgument message:@"level 必须是有限数字"];
    level = MAX(0.0, MIN(1.0, level));
    ODBrightnessSetFunc setFunc = NULL;
    ODDaemonLoadBrightnessSymbols(NULL, &setFunc);
    if (!setFunc) return [ODResult error:ODCodeUnavailable message:@"BackBoard brightness API unavailable"];
    setFunc((float)level, true);
    return [ODResult okWithMessage:[NSString stringWithFormat:@"Brightness set to %.2f", level]];
}

static id ODDaemonAVSystemController(void) {
    // AVSystemController lives in Celestial (a dyld-cache framework on current
    // iOS). The daemon only links Foundation, so objc_getClass returns nil
    // until that image is loaded even though the public SDK lookups appear
    // valid at compile time. Load the owning frameworks lazily once; an
    // already-loaded image makes dlopen a refcount-only operation.
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (!objc_getClass("AVSystemController")) {
            dlopen("/System/Library/PrivateFrameworks/Celestial.framework/Celestial", RTLD_LAZY | RTLD_GLOBAL);
        }
        if (!objc_getClass("AVSystemController")) {
            dlopen("/System/Library/Frameworks/AVFAudio.framework/AVFAudio", RTLD_LAZY | RTLD_GLOBAL);
        }
        if (!objc_getClass("AVSystemController")) {
            dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY | RTLD_GLOBAL);
        }
    });
    Class cls = objc_getClass("AVSystemController");
    if (!cls || ![cls respondsToSelector:@selector(sharedAVSystemController)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(sharedAVSystemController));
}

static ODResult *ODCap_get_volume(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)p; (void)req;
    id controller = ODDaemonAVSystemController();
    SEL selector = NSSelectorFromString(@"getVolume:forCategory:");
    if (!controller || ![controller respondsToSelector:selector]) {
        return [ODResult error:ODCodeUnavailable message:@"AVSystemController getVolume:forCategory: unavailable"];
    }
    float volume = NAN;
    float *volumePointer = &volume;
    NSString *category = @"Audio/Video";
    NSMethodSignature *signature = [controller methodSignatureForSelector:selector];
    if (!signature) return [ODResult error:ODCodeUnavailable message:@"AVSystemController getVolume signature unavailable"];
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = controller;
    invocation.selector = selector;
    [invocation setArgument:&volumePointer atIndex:2];
    [invocation setArgument:&category atIndex:3];
    [invocation invoke];
    BOOL ok = NO;
    if (strcmp(signature.methodReturnType, @encode(BOOL)) == 0) {
        [invocation getReturnValue:&ok];
    }
    if (!ok || !isfinite(volume)) {
        return [ODResult error:ODCodeFailed message:@"AVSystemController getVolume returned NO or non-finite value"];
    }
    NSDictionary *payload = @{@"volume": @(MAX(0.0f, MIN(1.0f, volume)))};
    return [ODResult okWithPayload:payload message:ODDaemonJSONText(payload)];
}

static ODResult *ODCap_set_volume(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    id value = p[@"level"];
    if (![value isKindOfClass:[NSNumber class]]) {
        return [ODResult error:ODCodeInvalidArgument message:@"level 必须是数字"];
    }
    double level = [(NSNumber *)value doubleValue];
    if (!isfinite(level)) return [ODResult error:ODCodeInvalidArgument message:@"level 必须是有限数字"];
    level = MAX(0.0, MIN(1.0, level));
    id controller = ODDaemonAVSystemController();
    SEL selector = NSSelectorFromString(@"setVolumeTo:forCategory:");
    if (!controller || ![controller respondsToSelector:selector]) {
        return [ODResult error:ODCodeUnavailable message:@"AVSystemController setVolumeTo:forCategory: unavailable"];
    }
    float volume = (float)level;
    NSString *category = @"Audio/Video";
    NSMethodSignature *signature = [controller methodSignatureForSelector:selector];
    if (!signature) return [ODResult error:ODCodeUnavailable message:@"AVSystemController setVolumeTo signature unavailable"];
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = controller;
    invocation.selector = selector;
    [invocation setArgument:&volume atIndex:2];
    [invocation setArgument:&category atIndex:3];
    [invocation invoke];
    BOOL ok = YES;
    if (strcmp(signature.methodReturnType, @encode(BOOL)) == 0) {
        [invocation getReturnValue:&ok];
    }
    if (!ok) return [ODResult error:ODCodeFailed message:@"setVolumeTo:forCategory: returned NO"];
    return [ODResult okWithMessage:[NSString stringWithFormat:@"Volume set to %.2f", level]];
}
static ODResult *ODCap_debug_net(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!net"];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_vc_clear(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!vccl"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_vc_log(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!vclog"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_debug_log_tail(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!log"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODDaemonCommand(raw);
}
static ODResult *ODCap_read_file_base64(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!get %@", ODCapArg(p, @"path")];
    return ODDaemonCommand(raw);
}
OD_CAPABILITY(@"debug_safe_mode", OD_RISK_SYSTEM, @"安全模式标记与恢复入口", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_safe_mode)
OD_CAPABILITY(@"debug_layout", OD_RISK_VIEW, @"读取 UI 布局与安全区信息", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_layout)
OD_CAPABILITY(@"debug_userspace_reboot", OD_RISK_SYSTEM, @"用户态重启 SpringBoard", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_userspace_reboot)
OD_CAPABILITY(@"list_processes", OD_RISK_VIEW, @"列出设备进程", @"{\"type\":\"object\",\"properties\":{\"filter\":{\"type\":\"string\"}}}", ODCap_list_processes)
OD_CAPABILITY(@"read_text_file", OD_RISK_VIEW, @"读取设备上的文本文件", @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", ODCap_read_text_file)
OD_CAPABILITY(@"debug_plist", OD_RISK_VIEW, @"读取设备上的 plist 文件", @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", ODCap_debug_plist)
OD_CAPABILITY(@"debug_auto_inject", OD_RISK_SYSTEM, @"自动注入守护行为的查看与开关", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_auto_inject)
OD_CAPABILITY(@"debug_inject", OD_RISK_SYSTEM, @"向目标进程注入 dylib", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_inject)
OD_CAPABILITY(@"debug_exec_probe", OD_RISK_SYSTEM, @"远端执行探针", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_exec_probe)
OD_CAPABILITY(@"debug_window_probe", OD_RISK_VIEW, @"探测目标进程窗口信息", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_window_probe)
OD_CAPABILITY(@"debug_hijack", OD_RISK_SYSTEM, @"劫持目标线程加载 dylib", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_hijack)
OD_CAPABILITY(@"debug_frida_dlopen", OD_RISK_SYSTEM, @"走 Frida 路径远程加载 dylib", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_frida_dlopen)
OD_CAPABILITY(@"debug_direct_dlopen", OD_RISK_SYSTEM, @"直接改写线程状态加载 dylib", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_direct_dlopen)
OD_CAPABILITY(@"debug_call", OD_RISK_SYSTEM, @"远程直接调用目标符号", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_call)
OD_CAPABILITY(@"debug_pthread_dlopen", OD_RISK_SYSTEM, @"远端 pthread 方式加载 dylib", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_pthread_dlopen)
OD_CAPABILITY(@"debug_rx_test", OD_RISK_SYSTEM, @"远端执行环境实验", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_rx_test)
OD_CAPABILITY(@"debug_spawn", OD_RISK_SYSTEM, @"在设备上派生进程", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_spawn)
OD_CAPABILITY(@"debug_notify", OD_RISK_SYSTEM, @"发送 Darwin 通知", @"{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}},\"required\":[\"name\"]}", ODCap_debug_notify)
OD_CAPABILITY(@"file_put_begin", OD_RISK_SYSTEM, @"开始分块上传文件", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_file_put_begin)
OD_CAPABILITY(@"file_put_end", OD_RISK_SYSTEM, @"结束分块上传文件", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_file_put_end)
OD_CAPABILITY(@"install_deb", OD_RISK_SYSTEM, @"安装 deb 测试包", @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", ODCap_install_deb)
OD_CAPABILITY(@"debug_restart", OD_RISK_SYSTEM, @"重启 ODebug 插件/应用", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_restart)
OD_CAPABILITY(@"debug_images", OD_RISK_VIEW, @"查看进程已加载镜像", @"{\"type\":\"object\",\"properties\":{\"filter\":{\"type\":\"string\"}}}", ODCap_debug_images)
OD_CAPABILITY(@"debug_re", OD_RISK_SYSTEM, @"远端动态逆向证据命令", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_re)
OD_CAPABILITY(@"debug_rescue", OD_RISK_SYSTEM, @"独立救援通道与恢复记录", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_rescue)
OD_CAPABILITY(@"debug_replica", OD_RISK_VIEW, @"复刻/镜像相关诊断", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_replica)
OD_CAPABILITY(@"debug_sym", OD_RISK_VIEW, @"查询目标进程符号地址", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_sym)
OD_CAPABILITY(@"debug_task_probe", OD_RISK_SYSTEM, @"检测 task_for_pid 与远程内存权限", @"{\"type\":\"object\",\"properties\":{\"pid\":{\"type\":\"integer\"}},\"required\":[\"pid\"]}", ODCap_debug_task_probe)
OD_CAPABILITY(@"get_device_info", OD_RISK_VIEW, @"读取设备型号、系统、越狱类型与资源信息",
    @"{\"type\":\"object\",\"properties\":{\"debug\":{\"type\":\"boolean\"}}}", ODCap_get_device_info)
OD_CAPABILITY(@"get_brightness", OD_RISK_VIEW, @"读取系统屏幕亮度（0.0-1.0）", @"{\"type\":\"object\",\"properties\":{}}", ODCap_get_brightness)
OD_CAPABILITY(@"set_brightness", OD_RISK_SYSTEM, @"设置系统屏幕亮度（0.0-1.0）",
    @"{\"type\":\"object\",\"properties\":{\"level\":{\"type\":\"number\"}},\"required\":[\"level\"]}", ODCap_set_brightness)
OD_CAPABILITY(@"get_volume", OD_RISK_VIEW, @"读取系统媒体音量（0.0-1.0）", @"{\"type\":\"object\",\"properties\":{}}", ODCap_get_volume)
OD_CAPABILITY(@"set_volume", OD_RISK_SYSTEM, @"设置系统媒体音量（0.0-1.0）",
    @"{\"type\":\"object\",\"properties\":{\"level\":{\"type\":\"number\"}},\"required\":[\"level\"]}", ODCap_set_volume)
OD_CAPABILITY(@"debug_net", OD_RISK_VIEW, @"查看网络接口与地址信息", @"{\"type\":\"object\"}", ODCap_debug_net)
OD_CAPABILITY(@"debug_vc_clear", OD_RISK_SYSTEM, @"清空视图树回传缓冲", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_vc_clear)
OD_CAPABILITY(@"debug_vc_log", OD_RISK_VIEW, @"读取视图树回传缓冲", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_vc_log)
OD_CAPABILITY(@"debug_log_tail", OD_RISK_VIEW, @"读取 daemon 自身日志尾部", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_log_tail)
OD_CAPABILITY(@"read_file_base64", OD_RISK_VIEW, @"以 base64 读取设备文件", @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", ODCap_read_file_base64)

OD_LEGACY(@"!safe", ODDaemonLegacyParser)
OD_LEGACY(@"!layout", ODDaemonLegacyParser)
OD_LEGACY(@"!ureboot", ODDaemonLegacyParser)
OD_LEGACY(@"!ps", ODDaemonLegacyParser)
OD_LEGACY(@"!ls", ODDaemonLegacyParser)
OD_LEGACY(@"!cat", ODDaemonLegacyParser)
OD_LEGACY(@"!plist", ODDaemonLegacyParser)
OD_LEGACY(@"!auto", ODDaemonLegacyParser)
OD_LEGACY(@"!inject", ODDaemonLegacyParser)
OD_LEGACY(@"!exec", ODDaemonLegacyParser)
OD_LEGACY(@"!win", ODDaemonLegacyParser)
OD_LEGACY(@"!hj", ODDaemonLegacyParser)
OD_LEGACY(@"!fd", ODDaemonLegacyParser)
OD_LEGACY(@"!dld", ODDaemonLegacyParser)
OD_LEGACY(@"!call", ODDaemonLegacyParser)
OD_LEGACY(@"!pth", ODDaemonLegacyParser)
OD_LEGACY(@"!rx", ODDaemonLegacyParser)
OD_LEGACY(@"!spawn", ODDaemonLegacyParser)
OD_LEGACY(@"!run", ODDaemonLegacyParser)
OD_LEGACY(@"!notify", ODDaemonLegacyParser)
OD_LEGACY(@"!putb", ODDaemonLegacyParser)
OD_LEGACY(@"!pute", ODDaemonLegacyParser)
OD_LEGACY(@"!dpkg", ODDaemonLegacyParser)
OD_LEGACY(@"!restart", ODDaemonLegacyParser)
OD_LEGACY(@"!imgs", ODDaemonLegacyParser)
OD_LEGACY(@"!re", ODDaemonLegacyParser)
OD_LEGACY(@"!rescue", ODDaemonLegacyParser)
OD_LEGACY(@"!replica", ODDaemonLegacyParser)
OD_LEGACY(@"!sym", ODDaemonLegacyParser)
OD_LEGACY(@"!tp", ODDaemonLegacyParser)
OD_LEGACY(@"!sys", ODDaemonLegacyParser)
OD_LEGACY(@"!net", ODDaemonLegacyParser)
OD_LEGACY(@"!vccl", ODDaemonLegacyParser)
OD_LEGACY(@"!vclog", ODDaemonLegacyParser)
OD_LEGACY(@"!log", ODDaemonLegacyParser)
OD_LEGACY(@"!get", ODDaemonLegacyParser)
