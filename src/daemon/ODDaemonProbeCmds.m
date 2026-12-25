#import "ODDaemonInternal.h"
/// 用来区分「匿名 RWX 到底能不能执行」和「pthread_create/dlopen 才崩」。
NSString *cmdExecProbe(NSString *arg) {
    NSArray *parts = [trim(arg) componentsSeparatedByString:@" "];
    NSString *who = parts.count > 0 ? parts[0] : @"";
    NSString *mode = parts.count > 1 ? parts[1] : @"code";
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !exec <pid|springboard|self> [code|sleep|clone]\n";
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    NSMutableString *out = [NSMutableString stringWithFormat:@"目标 pid=%d 模式=%@\n", pid, mode];
    odbg_image_t *imgs = NULL;
    int nimg = remoteImages(task, &imgs);
    [out appendFormat:@"镜像数=%d\n", nimg];
    uint64_t sleepAddr = imgs ? remoteSymbol(task, imgs, nimg, "libsystem_c.dylib", "sleep") : 0;
    uint64_t pauseAddr = imgs ? remoteSymbol(task, imgs, nimg, "libsystem_c.dylib", "pause") : 0;
    uint64_t getpidAddr = imgs ? remoteSymbol(task, imgs, nimg, "libsystem_kernel.dylib", "getpid") : 0;
    [out appendFormat:@"远端 sleep=0x%llx pause=0x%llx getpid=0x%llx\n", sleepAddr, pauseAddr, getpidAddr];
    const mach_vm_size_t kRegion = 0x4000;
    mach_vm_address_t mem = 0;
    kr = mach_vm_allocate(task, &mem, kRegion, VM_FLAGS_ANYWHERE);
    [out appendFormat:@"allocate => %s addr=0x%llx\n", mach_error_string(kr), mem];
    if (kr != KERN_SUCCESS) { if (imgs) free(imgs); mach_port_deallocate(mach_task_self(), task); return out; }
    kr = mach_vm_protect(task, mem, kRegion, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE);
    [out appendFormat:@"protect RWX => %s\n", mach_error_string(kr)];
    mach_vm_address_t codeAddr = mem + 0x1000;
    mach_vm_address_t flagAddr = mem + 0x2000;
    uint64_t sentinel = 0xDEADBEEFCAFEBABEULL;
    mach_vm_write(task, flagAddr, (vm_offset_t)&sentinel, sizeof(sentinel));
    arm_thread_state64_t st;
    memset(&st, 0, sizeof(st));
    BOOL libMode = [mode isEqualToString:@"lib"];
    BOOL nopMode = [mode isEqualToString:@"nop"] && !libMode;
    BOOL rawMode = nopMode || [mode isEqualToString:@"raw"];
    BOOL cloneMode = [mode isEqualToString:@"clone"] || libMode;
    uint64_t wantPC = codeAddr;
    if (cloneMode) {
        // ★ 关键实验：从目标已有线程克隆线程状态，这样 SP/flags 是内核自己写出来的合法（带签名）形式，
        // 只把 PC 换成我们要去的地址。用来区分「是我们的裸 SP 被内核当作签名指针处理坏了」还是「匿名页不可执行」。
        thread_act_array_t list = NULL; mach_msg_type_number_t cnt = 0;
        kern_return_t tk = task_threads(task, &list, &cnt);
        mach_msg_type_number_t sc0 = ARM_THREAD_STATE64_COUNT;
        kern_return_t gk0 = tk == KERN_SUCCESS && cnt > 0
            ? thread_get_state(list[0], ARM_THREAD_STATE64, (thread_state_t)&st, &sc0) : tk;
        [out appendFormat:@"克隆线程状态 => %s (线程数=%d)\n", mach_error_string(gk0), cnt];
        if (cnt && list) { for (mach_msg_type_number_t i = 0; i < cnt; i++) mach_port_deallocate(mach_task_self(), list[i]); vm_deallocate(mach_task_self(), (vm_address_t)list, cnt * sizeof(thread_act_t)); }
        if (gk0 != KERN_SUCCESS) {
            mach_vm_deallocate(task, mem, kRegion);
            if (imgs) free(imgs);
            mach_port_deallocate(mach_task_self(), task);
            return out;
        }
        wantPC = libMode ? (getpidAddr ? getpidAddr : codeAddr) : (sleepAddr ? sleepAddr : codeAddr);
        if (!libMode) st.__x[0] = 5;
        if (pauseAddr) {
            void *pre = ptrauth_sign_unauthenticated((void *)(uintptr_t)pauseAddr, ptrauth_key_function_pointer, 0);
#if __has_feature(ptrauth_calls)
            __darwin_arm_thread_state64_set_lr_fptr(st, pre);
#else
            st.__lr = (uint64_t)(uintptr_t)pre;
#endif
        }
    }
    if (libMode) {
        [out appendFormat:@"模式=lib：PC→远端 getpid（不碰 TLS 的库函数），SP 用克隆值\n"];
    } else if (cloneMode) {
        [out appendFormat:@"模式=clone：PC→sleep(5) 用 SDK 访问器写入，SP 用克隆值\n"];
    } else if ([mode isEqualToString:@"sleep"] && sleepAddr) {
        wantPC = sleepAddr;
        st.__x[0] = 5;
        [out appendFormat:@"模式=sleep：PC 指向远端 %@ 的真实函数（不是匿名页）\n", @"sleep"];
    } else if (nopMode) {
        uint32_t c[4]; c[0] = 0x14000000u;   // b .  只自旋，不碰任何内存/库
        kr = mach_vm_write(task, codeAddr, (vm_offset_t)c, 4);
        [out appendFormat:@"write nop 自旋(1 insn) => %s\n", mach_error_string(kr)];
    } else {
        uint32_t c[16]; int nc = 0;
        emitMov64(c, &nc, 19, flagAddr);
        emitMov64(c, &nc, 0, 0x1234567890ULL);
        c[nc++] = 0xF9000260u;                 // str x0, [x19]
        c[nc++] = 0x14000000u;                 // b .
        kr = mach_vm_write(task, codeAddr, (vm_offset_t)c, (mach_msg_type_number_t)(nc * 4));
        [out appendFormat:@"write shellcode(%d insn) => %s\n", nc, mach_error_string(kr)];
    }
    if (cloneMode) {
#if __has_feature(ptrauth_calls)
        // 用 SDK 的“已签名函数指针”访问器写 PC：它做 auth_and_resign（function_pointer → process_independent_code + "pc"）
        void *pcPre = ptrauth_sign_unauthenticated((void *)(uintptr_t)wantPC, ptrauth_key_function_pointer, 0);
        __darwin_arm_thread_state64_set_pc_fptr(st, pcPre);
#else
        st.__pc = wantPC;
#endif
    } else if (rawMode) {
#if __has_feature(ptrauth_calls)
        // ★ 关键：按 SDK 约定把三个指针都“签好”再交给内核（SP 用 data 密钥 + "sp"，PC/LR 用 code 密钥 + "pc"/"lr"）
        st.__opaque_sp = odbgSignSP(mem + kRegion - 64);
        st.__opaque_pc = odbgSignPC(wantPC);
        st.__opaque_lr = odbgSignLR(pauseAddr ? pauseAddr : 0);
        st.__opaque_flags = 0;
#else
        st.__sp = mem + kRegion - 64;
        st.__pc = wantPC;
#endif
    } else {
#if __has_feature(ptrauth_calls)
        st.__opaque_sp = (void *)(uintptr_t)(mem + kRegion - 64);
        st.__opaque_pc = (void *)(uintptr_t)wantPC;
        st.__opaque_flags = 0x1;   // NO_PTRAUTH：告诉内核这组指针没有签名
#else
        st.__sp = mem + kRegion - 64;
        st.__pc = wantPC;
#endif
    }
    thread_act_t th = MACH_PORT_NULL;
    applog(@"[exec] pid=%d mode=%@ mem=0x%llx wantPC=0x%llx", pid, mode, (uint64_t)mem, wantPC);
    kr = thread_create(task, &th);                      // ★ 三步式：先只创建（挂起态）
    applog(@"[exec] thread_create => %s port=0x%x", mach_error_string(kr), th);
    [out appendFormat:@"thread_create => %s port=0x%x\n", mach_error_string(kr), th];
    if (kr == KERN_SUCCESS) {
        kr = thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, ARM_THREAD_STATE64_COUNT);
        applog(@"[exec] set_state => %s", mach_error_string(kr));
        [out appendFormat:@"thread_set_state => %s\n", mach_error_string(kr)];
        {   // resume 之前回读：这是内核真正存下来的状态，线程还没机会跑
            arm_thread_state64_t r2; memset(&r2, 0, sizeof(r2));
            mach_msg_type_number_t sc2 = ARM_THREAD_STATE64_COUNT;
            kern_return_t g2 = thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&r2, &sc2);
#if __has_feature(ptrauth_calls)
            applog(@"[exec] resume 前回读 => %s pc=0x%llx sp=0x%llx lr=0x%llx flags=0x%x",
                   mach_error_string(g2), (uint64_t)(uintptr_t)r2.__opaque_pc,
                   (uint64_t)(uintptr_t)r2.__opaque_sp, (uint64_t)(uintptr_t)r2.__opaque_lr, r2.__opaque_flags);
#else
            applog(@"[exec] resume 前回读 => %s pc=0x%llx sp=0x%llx lr=0x%llx",
                   mach_error_string(g2), (uint64_t)(uintptr_t)r2.__pc,
                   (uint64_t)(uintptr_t)r2.__sp, (uint64_t)(uintptr_t)r2.__lr);
#endif
        }
        kr = thread_resume(th);
        applog(@"[exec] resume => %s", mach_error_string(kr));
        [out appendFormat:@"thread_resume => %s\n", mach_error_string(kr)];
        usleep(300 * 1000);
        thread_suspend(th);
        arm_thread_state64_t cur;
        mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
        kern_return_t gk = thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&cur, &sc);
#if __has_feature(ptrauth_calls)
        uint64_t curpc = (uint64_t)(uintptr_t)cur.__opaque_pc, cursp = (uint64_t)(uintptr_t)cur.__opaque_sp;
        uint32_t curflags = cur.__opaque_flags;
#else
        uint64_t curpc = (uint64_t)(uintptr_t)cur.__pc, cursp = (uint64_t)(uintptr_t)cur.__sp;
        uint32_t curflags = 0;
#endif
        thread_basic_info_data_t tbi2; mach_msg_type_number_t tc2 = THREAD_BASIC_INFO_COUNT;
        kern_return_t ik = thread_info(th, THREAD_BASIC_INFO, (thread_info_t)&tbi2, &tc2);
        [out appendFormat:@"get_state => %s pc=0x%llx sp=0x%llx flags=0x%x（期望 pc=0x%llx）\n",
                          mach_error_string(gk), curpc, cursp, curflags, wantPC];
        if (ik == KERN_SUCCESS)
            [out appendFormat:@"thread_info => run_state=%d suspend_count=%d cpu=%d\n",
                              tbi2.run_state, tbi2.suspend_count, tbi2.cpu_usage];
        thread_resume(th);
        uint64_t r = sentinel;
        for (int i = 0; i < 30; i++) { usleep(100 * 1000); if (!vmRead(task, flagAddr, &r, sizeof(r))) break; if (r != sentinel) break; }
        if (nopMode)
            [out appendFormat:@"（nop 模式，指针已按 SDK 约定签名）线程仍在 = %@\n", gk == KERN_SUCCESS ? @"✅ 是（匿名 RWX 页可以取指执行）" : @"❌ 否（线程已死 ⇒ 多半是 W^X/AMFI 判死匿名取指）"];
        else if (libMode)
            [out appendFormat:@"（lib 模式 getpid）线程仍在 = %@\n", gk == KERN_SUCCESS ? @"✅ 是（裸线程能跑不碰 TLS 的库函数）" : @"❌ 否（线程已死）"];
        else if (cloneMode)
            [out appendFormat:@"（clone 模式）线程仍在 = %@\n", gk == KERN_SUCCESS ? @"✅ 是（克隆状态 + 访问器写 PC 可行）" : @"❌ 否（线程已死）"];
        else if ([mode isEqualToString:@"sleep"])
            [out appendFormat:@"（sleep 模式）线程仍在 = %@\n", gk == KERN_SUCCESS ? @"是（能跑库函数）" : @"否（线程已死）"];
        else
            [out appendFormat:@"flag=0x%llx ⇒ shellcode %@\n", r,
                              r == 0x1234567890ULL ? @"✅ 确实在远端跑起来了（匿名 RWX 可执行）" : @"❌ 没跑起来（页面不可执行 / 线程没被调度）"];
        thread_terminate(th);
        mach_port_deallocate(mach_task_self(), th);
    }
    mach_vm_deallocate(task, mem, kRegion);
    if (imgs) free(imgs);
    mach_port_deallocate(mach_task_self(), task);
    return out;
}

/// !win <pid|springboard|self> [秒数] —— 只**采样**目标线程的 run_state，看它有没有「用户态运行窗口」
/// （注入必须抓到这种窗口：阻塞在 syscall 里的线程改 PC 不会被内核执行）。完全不改动目标，安全。
NSString *cmdWindowProbe(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (!parts.count || !parts[0].length) return @"用法: !win <pid|springboard|self> [秒数]\n";
    NSString *who = parts[0];
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !win <pid|springboard|self> [秒数]\n";
    int secs = parts.count > 1 ? atoi(parts[1].UTF8String) : 10;
    if (secs < 1) secs = 1;
    if (secs > 120) secs = 120;
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    NSMutableString *out = [NSMutableString stringWithFormat:@"目标 pid=%d，采样 %d 秒（每 100ms 一次，只读）\n", pid, secs];
    int samples = secs * 10, withWin = 0, maxRun = 0, maxTotal = 0, firstWin = -1, lastRun = 0;
    for (int t = 0; t < samples; t++) {
        thread_act_array_t list = NULL; mach_msg_type_number_t cnt = 0;
        if (task_threads(task, &list, &cnt) != KERN_SUCCESS) break;
        int run = 0;
        for (mach_msg_type_number_t i = 0; i < cnt; i++) {
            thread_basic_info_data_t tbi; mach_msg_type_number_t tc = THREAD_BASIC_INFO_COUNT;
            if (thread_info(list[i], THREAD_BASIC_INFO, (thread_info_t)&tbi, &tc) == KERN_SUCCESS
                && tbi.run_state == TH_STATE_RUNNING) run++;
            mach_port_deallocate(mach_task_self(), list[i]);
        }
        vm_deallocate(mach_task_self(), (vm_address_t)list, cnt * sizeof(thread_act_t));
        if (run > 0) { withWin++; if (firstWin < 0) firstWin = t; }
        lastRun = run;
        if (run > maxRun) maxRun = run;
        if ((int)cnt > maxTotal) maxTotal = (int)cnt;
        usleep(100 * 1000);
    }
    [out appendFormat:@"有用户态窗口的采样=%d/%d（%.0f%%）", withWin, samples, samples ? 100.0 * withWin / samples : 0.0];
    if (firstWin >= 0) [out appendFormat:@"，首次出现在第 %.1f 秒", firstWin / 10.0];
    [out appendFormat:@"\nRUNNING 峰值=%d，最后一次采样 RUNNING=%d，线程数峰值=%d\n", maxRun, lastRun, maxTotal];
    if (withWin == 0) [out appendString:@"⚠️ 全程没有任何线程在用户态运行 ⇒ 此刻无法注入（点亮/触摸屏幕制造活动后再试）\n"];
    mach_port_deallocate(mach_task_self(), task);
    return out;
}

/// !hj <pid|springboard|self> write [文本] —— 劫持目标已有线程调 write(1, 文本, n)
/// !hj <pid|springboard|self> open <路径>   —— 劫持目标已有线程调 dlopen(路径, RTLD_NOW|RTLD_GLOBAL)
/// 只调用共享缓存里已签名的库函数（不写匿名代码）；LR 一律设成 pause，让被劫持线程停在
/// 那里**不返回**——这样能把「劫持到底有没有生效」和「返回原处会不会把进程弄死」分开看。
NSString *cmdHijack(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count < 2) return @"用法: !hj <pid|springboard|self> write [文本] | !hj <pid> open <dylib路径>\n";
    NSString *who = parts[0], *mode = parts[1];
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !hj <pid|springboard|self> write|open ...\n";
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    NSMutableString *out = [NSMutableString stringWithFormat:@"目标 pid=%d 模式=%@\n", pid, mode];
    odbg_image_t *imgs = NULL;
    int nimg = remoteImages(task, &imgs);
    uint64_t writeAddr  = imgs ? remoteSymbol(task, imgs, nimg, "libsystem_kernel.dylib", "write") : 0;
    uint64_t pauseAddr  = imgs ? remoteSymbol(task, imgs, nimg, "libsystem_c.dylib", "pause") : 0;
    uint64_t dlopenAddr = imgs ? remoteSymbol(task, imgs, nimg, "libdyld.dylib", "dlopen") : 0;
    [out appendFormat:@"镜像=%d write@0x%llx pause@0x%llx dlopen@0x%llx\n", nimg, writeAddr, pauseAddr, dlopenAddr];
    BOOL isWrite = [mode isEqualToString:@"write"];
    NSString *payload = nil;
    if (isWrite) {
        payload = parts.count > 2 ? [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@" "]
                                  : @"ODBG-HIJACK-HI\n";
    } else {
        if (parts.count < 3) { if (imgs) free(imgs); mach_port_deallocate(mach_task_self(), task); return @"用法: !hj <pid> open <dylib路径>\n"; }
        payload = parts[2];
    }
    uint64_t fnAddr = isWrite ? writeAddr : dlopenAddr;
    if (!fnAddr || !pauseAddr) {
        if (imgs) free(imgs); mach_port_deallocate(mach_task_self(), task);
        return [out stringByAppendingString:@"❌ 定位不到 write/dlopen/pause（远端符号解析失败）\n"];
    }
    const mach_vm_size_t kRegion = 0x4000;
    mach_vm_address_t mem = 0;
    kr = mach_vm_allocate(task, &mem, kRegion, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        if (imgs) free(imgs); mach_port_deallocate(mach_task_self(), task);
        return [out stringByAppendingString:@"❌ 分配远端内存失败\n"];
    }
    mach_vm_address_t argAddr = mem + 0x800;
    const char *ps = payload.UTF8String;
    mach_vm_write(task, argAddr, (vm_offset_t)ps, (mach_msg_type_number_t)strlen(ps) + 1);
    thread_act_array_t list = NULL;
    mach_msg_type_number_t cnt = 0;
    kr = task_threads(task, &list, &cnt);
    [out appendFormat:@"task_threads=%s 线程数=%d\n", mach_error_string(kr), cnt];
    BOOL alive = YES;
    int aliveCnt = -1;
    if (kr == KERN_SUCCESS) {
        // ★ 优先挑「正在用户态运行」的线程：阻塞在 syscall 里的线程改 PC 不会被执行
        int pick = -1;
        for (mach_msg_type_number_t i = 0; i < cnt; i++) {
            thread_basic_info_data_t tbi; mach_msg_type_number_t tc = THREAD_BASIC_INFO_COUNT;
            if (thread_info(list[i], THREAD_BASIC_INFO, (thread_info_t)&tbi, &tc) == KERN_SUCCESS
                && tbi.run_state == TH_STATE_RUNNING) { pick = (int)i; break; }
        }
        if (pick < 0) pick = 0;
        [out appendFormat:@"选中的线程=%d（-1 之前没找到用户态运行中的线程就退回 0）\n", pick];
        for (mach_msg_type_number_t i = (mach_msg_type_number_t)pick; i < cnt; i++) {
            thread_act_t th = list[i];
            thread_basic_info_data_t b2; mach_msg_type_number_t bc = THREAD_BASIC_INFO_COUNT;
            int rsNow = -1;
            if (thread_info(th, THREAD_BASIC_INFO, (thread_info_t)&b2, &bc) == KERN_SUCCESS) rsNow = b2.run_state;
            if (thread_suspend(th) != KERN_SUCCESS) continue;
            arm_thread_state64_t st; memset(&st, 0, sizeof(st));
            mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
            if (thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, &sc) != KERN_SUCCESS) { thread_resume(th); continue; }
#if __has_feature(ptrauth_calls)
            uint64_t origPC = (uint64_t)(uintptr_t)st.__opaque_pc;
#else
            uint64_t origPC = (uint64_t)(uintptr_t)st.__pc;
#endif
            arm_thread_state64_t ns = st;
            if (isWrite) { ns.__x[0] = 1; ns.__x[1] = (uint64_t)argAddr; ns.__x[2] = (uint64_t)strlen(ps); }
            else         { ns.__x[0] = (uint64_t)argAddr; ns.__x[1] = 3; }
#if __has_feature(ptrauth_calls)
            __darwin_arm_thread_state64_set_pc_fptr(ns, odbgPreSignedPC(fnAddr));
            __darwin_arm_thread_state64_set_lr_fptr(ns, odbgPreSignedLR(pauseAddr));
#else
            ns.__pc = fnAddr; ns.__lr = pauseAddr;
#endif
            kern_return_t sk = thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&ns, ARM_THREAD_STATE64_COUNT);
            thread_resume(th);
            [out appendFormat:@"劫持线程 %d/%d set_state=%s origPC=0x%llx fn=0x%llx run_state=%d\n", i, cnt, mach_error_string(sk), origPC, fnAddr, rsNow];
            if (rsNow != TH_STATE_RUNNING) {
                kern_return_t ak = thread_abort(th);
                [out appendFormat:@"  ⇒ 非用户态运行中（run_state=%d）⇒ thread_abort=%s\n", rsNow, mach_error_string(ak)];
            }
            for (int k = 0; k < 10; k++) {
                usleep(200 * 1000);
                odbg_image_t *i2 = NULL;
                int n2 = remoteImages(task, &i2);
                if (i2) free(i2);
                if (n2 < 0) { alive = NO; break; }
            }
            if (alive) {
                odbg_image_t *i2 = NULL;
                aliveCnt = remoteImages(task, &i2);
                if (i2) {
                    if (!isWrite) {
                        const char *leaf = strrchr(ps, '/'); leaf = leaf ? leaf + 1 : ps;
                        for (int j = 0; j < aliveCnt; j++)
                            if (strstr(i2[j].path, leaf)) [out appendFormat:@"✅ 远端镜像表里已出现: %@\n", @(i2[j].path)];
                    }
                    free(i2);
                }
            }
            [out appendFormat:@"结果: 目标 %@，远端镜像数=%d\n", alive ? @"✅ 还活着" : @"❌ 已死", aliveCnt];
            if (alive) {   // 把线程恢复原状，别把它永远停在 pause
                thread_suspend(th);
                thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, ARM_THREAD_STATE64_COUNT);
                thread_resume(th);
            }
            break;   // 只试第一个能挂起的线程
        }
    }
    if (list) {
        for (mach_msg_type_number_t i = 0; i < cnt; i++) mach_port_deallocate(mach_task_self(), list[i]);
        vm_deallocate(mach_task_self(), (vm_address_t)list, cnt * sizeof(thread_act_t));
    }
    if (imgs) free(imgs);
    mach_vm_deallocate(task, mem, kRegion);
    mach_port_deallocate(mach_task_self(), task);
    return out;
}

/// 起一个一次性进程当注入试验靶子（不会被 odebugd 退出带走）
NSString *cmdSpawn(NSString *arg) {
    NSString *line = trim(arg);
    if (!line.length) return @"用法: !spawn <可执行文件> [参数...]\n";
    const char *cs = line.UTF8String;
    char *argv[64]; int n = 0;
    char *buf = strdup(cs);
    char *save = NULL;
    for (char *t = strtok_r(buf, " ", &save); t && n < 62; t = strtok_r(NULL, " ", &save)) argv[n++] = t;
    argv[n] = NULL;
    if (n == 0) { free(buf); return @"用法: !spawn <可执行文件> [参数...]\n"; }
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID);
    posix_spawn_file_actions_t fa;                 // ★ 把 3 以上的 fd 全关掉（含 odebugd 的监听 socket）
    posix_spawn_file_actions_init(&fa);
    int maxfd = getdtablesize();
    if (maxfd > 512) maxfd = 512;
    for (int i = 3; i < maxfd; i++)
        if (fcntl(i, F_GETFD) != -1) posix_spawn_file_actions_addclose(&fa, i);   // 只关真正打开的 fd，否则 addclose 会 EBADF
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], &fa, &attr, argv, environ);
    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&attr);
    free(buf);
    if (rc == 0)
        return [NSString stringWithFormat:@"posix_spawn rc=0 pid=%d\n", pid];
    return [NSString stringWithFormat:
        @"posix_spawn rc=%d error=%d pid=%d（检查绝对路径、执行权限和 shebang）\n",
        rc, rc, pid];
}

NSString *cmdInjectImpl(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count == 0 || parts[0].length == 0) {
        return @"用法: !inject <pid|springboard> [dylib路径]\n"
               @"  默认注入 ODebug.dylib（会先确保 libellekit 已加载，因为 ODebug 需要它的 MSHookMessageEx）\n";
    }
    pid_t pid = 0;
    if ([parts[0].lowercaseString hasPrefix:@"spring"]) {
        pid = pidOfName("SpringBoard");
    } else {
        pid = (pid_t)strtol(parts[0].UTF8String, NULL, 10);
    }
    if (pid <= 0) return [NSString stringWithFormat:@"❌ 找不到目标进程: %@\n", parts[0]];

    NSString *dylib = parts.count > 1 ? parts[1] : odbgDefaultPluginPath();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dylib]) {
        return [NSString stringWithFormat:@"❌ dylib 不存在: %@\n", dylib];
    }

    applog(@"[inject] 目标 pid=%d dylib=%@", pid, dylib);
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"目标 pid=%d，dylib=%s\n", pid, dylib.UTF8String];

    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    [out appendFormat:@"task_for_pid => %s(%d)\n", mach_error_string(kr), kr];
    if (kr != KERN_SUCCESS) return out;

    // ODebug 依赖 substrate API（MSHookMessageEx）。真机正常模式下该符号由 <jbroot>/usr/lib/libellekit.dylib
    // 提供（实测 SpringBoard 的 1375 个镜像里没有任何名字含 substrate 的库）；安全模式下 tweak 加载器没跑
    // ⇒ ellekit 不在，dlopen ODebug 会因符号缺失失败 ⇒ 先补依赖，再注入目标。
    // ★ 依赖检查：ODebug 唯一的非系统依赖符号是 substrate 的 MSHookMessageEx。正常模式下它由
    //   libellekit / CydiaSubstrate / roothidehooks 任一提供（实测 SpringBoard 里挂的是
    //   basebin/fallback/CydiaSubstrate.framework/CydiaSubstrate，**没有** libellekit.dylib）⇒
    //   只要远端能解析到这个符号就跳过依赖加载，免得在 SpringBoard 里做多余的线程劫持。
    BOOL haveHook = NO;
    {
        odbg_image_t *deps = NULL;
        int ndeps = remoteImages(task, &deps);
        if (ndeps > 0) {
            const char *cands[] = {"libellekit", "CydiaSubstrate", "roothidehooks", "substrate"};
            for (int ci = 0; ci < 4 && !haveHook; ci++)
                if (remoteSymbol(task, deps, ndeps, cands[ci], "MSHookMessageEx")) haveHook = YES;
        }
        if (deps) free(deps);
    }
    [out appendFormat:@"[依赖] 远端已能解析 MSHookMessageEx ⇒ %@\n", haveHook ? @"跳过依赖加载" : @"需要补依赖"];
    if (!haveHook && ![dylib containsString:@"libellekit"]) {
        for (NSString *dep in @[[gJbroot stringByAppendingString:@"/usr/lib/libellekit.dylib"],
                                [gJbroot stringByAppendingString:@"/usr/lib/libsubstrate.dylib"]]) {
            if (![fm fileExistsAtPath:dep]) continue;
            NSString *d = nil;
            kr = remoteDlopen(task, dep.UTF8String, &d);
            [out appendFormat:@"[依赖] %@ => %@\n", dep.lastPathComponent, d];
            if ([d hasPrefix:@"✅"] || [d hasPrefix:@"已加载"]) break;
        }
    }
    NSString *d = nil;
    kr = remoteDlopen(task, dylib.UTF8String, &d);
    [out appendFormat:@"[目标] %@\n", d];
    mach_port_deallocate(mach_task_self(), task);
    return out;
}

