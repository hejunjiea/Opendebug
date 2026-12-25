#import "ODConsoleInternal.h"
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <sys/mman.h>
#import <string.h>

// ---- 内存补丁账本 ----
static NSMutableArray<NSDictionary *> *tan_memoryPatches = nil;
static NSUInteger tan_memoryPatchSequence = 0;

static NSString *tan_applyMemoryPatch(unsigned long long address,
                                      unsigned long long value,
                                      NSString *source) {
    if (!tan_isMappedRange((void *)(uintptr_t)address, 1)) {
        return [NSString stringWithFormat:
            @"地址未映射（越界或悬垂指针，已拒绝写入以免崩溃）: %#llx", address];
    }
    kern_return_t kr = vm_protect(mach_task_self(), (vm_address_t)address, 1, 0,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        return [NSString stringWithFormat:
            @"地址只读且提权失败（kr=%d），已拒绝写入: %#llx", kr, address];
    }
    unsigned char oldValue = *(unsigned char *)(uintptr_t)address;
    *(unsigned char *)(uintptr_t)address = (unsigned char)value;
    if (!tan_memoryPatches) tan_memoryPatches = [NSMutableArray array];
    NSUInteger patchID = ++tan_memoryPatchSequence;
    NSDictionary *record = @{
        @"id": @(patchID),
        @"address": @(address),
        @"old": @(oldValue),
        @"new": @(value & 0xff),
        @"source": source ?: @"manual",
        @"createdAt": [NSDate date],
        @"pid": @(getpid()),
    };
    @synchronized (tan_memoryPatches) {
        [tan_memoryPatches addObject:record];
    }
    return [NSString stringWithFormat:
        @"已写 %02llx → %#llx（patch=#%lu，old=%02x）",
        value & 0xff, address, (unsigned long)patchID, oldValue];
}

static NSString *tan_restoreMemoryPatch(NSDictionary *record) {
    unsigned long long address = [record[@"address"] unsignedLongLongValue];
    unsigned long long oldValue = [record[@"old"] unsignedLongLongValue];
    if (!tan_isMappedRange((void *)(uintptr_t)address, 1)) {
        return [NSString stringWithFormat:@"patch #%@ 地址已不可映射", record[@"id"]];
    }
    kern_return_t kr = vm_protect(mach_task_self(), (vm_address_t)address, 1, 0,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        return [NSString stringWithFormat:@"patch #%@ 恢复失败 kr=%d",
                record[@"id"], kr];
    }
    unsigned char current = *(unsigned char *)(uintptr_t)address;
    *(unsigned char *)(uintptr_t)address = (unsigned char)oldValue;
    return [NSString stringWithFormat:
        @"patch #%@ %#llx: %02x → %02x",
        record[@"id"], address, current, (unsigned char)oldValue];
}


BOOL tan_cmd_mem(int fd, NSString *raw) {
    if ([raw hasPrefix:@"!mem"]) {
        NSArray *parts = [[raw substringFromIndex:5] componentsSeparatedByString:@" "];
        parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count >= 1 && [parts[0] isEqualToString:@"patches"]) {
            NSMutableString *out = [NSMutableString stringWithFormat:
                @"内存补丁账本: %lu 项\n", (unsigned long)tan_memoryPatches.count];
            @synchronized (tan_memoryPatches) {
                for (NSDictionary *record in tan_memoryPatches) {
                    [out appendFormat:@"#%@ addr=%#llx old=%02x new=%02x %@\n",
                        record[@"id"],
                        [record[@"address"] unsignedLongLongValue],
                        [record[@"old"] unsignedIntValue],
                        [record[@"new"] unsignedIntValue],
                        record[@"source"] ?: @"manual"];
                }
            }
            tan_sendRsp(fd, out);
            return YES;
        }
        if (parts.count >= 2 && [parts[0] isEqualToString:@"undo"]) {
            NSMutableString *out = [NSMutableString string];
            @synchronized (tan_memoryPatches) {
                if ([parts[1] isEqualToString:@"all"]) {
                    for (NSDictionary *record in [tan_memoryPatches reverseObjectEnumerator]) {
                        [out appendFormat:@"%@\n", tan_restoreMemoryPatch(record)];
                    }
                    [tan_memoryPatches removeAllObjects];
                } else {
                    NSUInteger patchID = (NSUInteger)[parts[1] integerValue];
                    NSUInteger index = [tan_memoryPatches indexOfObjectPassingTest:
                        ^BOOL(NSDictionary *record, NSUInteger idx, BOOL *stop) {
                            return [record[@"id"] unsignedIntegerValue] == patchID;
                        }];
                    if (index == NSNotFound) {
                        [out appendFormat:@"❌ 找不到 patch #%lu", (unsigned long)patchID];
                    } else {
                        [out appendFormat:@"%@", tan_restoreMemoryPatch(tan_memoryPatches[index])];
                        [tan_memoryPatches removeObjectAtIndex:index];
                    }
                }
            }
            tan_sendRsp(fd, out);
            return YES;
        }
        if (parts.count >= 2 && [parts[0] isEqualToString:@"read"]) {
            unsigned long long addr = 0; NSUInteger len = 16;
            NSScanner *sc = [NSScanner scannerWithString:parts[1]]; [sc scanHexLongLong:&addr];
            if (parts.count >= 3) len = [parts[2] integerValue];
            if (len > 256) len = 256;
            if (addr > 0) {
                if (!tan_isReadableAddress((void *)(uintptr_t)addr)) {
                    tan_sendRsp(fd, [NSString stringWithFormat:@"地址不可读（悬垂指针或越界，已拒绝读取以免崩溃）: %#llx", addr]);
                    return YES;
                }
                NSMutableString *out = [NSMutableString stringWithFormat:@"%#llx:", addr];
                for (NSUInteger i = 0; i < len; i++) {
                    unsigned char b = ((unsigned char *)addr)[i];
                    [out appendFormat:@" %02x", b];
                }
                tan_sendRsp(fd, out);
            } else { tan_sendRsp(fd, @"地址无效"); }
        } else if (parts.count >= 3 &&
                   ([parts[0] isEqualToString:@"write"] || [parts[0] isEqualToString:@"patch"])) {
            unsigned long long addr = 0, val = 0;
            NSScanner *sc = [NSScanner scannerWithString:parts[1]]; [sc scanHexLongLong:&addr];
            NSScanner *sv = [NSScanner scannerWithString:parts[2]]; [sv scanHexLongLong:&val];
            if (addr > 0) {
                tan_sendRsp(fd, tan_applyMemoryPatch(addr, val, parts[0]));
            } else { tan_sendRsp(fd, @"地址无效"); }
        } else {
            tan_sendRsp(fd, @"用法: !mem read <addr> [len] | write|patch <addr> <byte> | patches | undo <id|all>");
        }
        return YES;
    }
    return NO;
}

