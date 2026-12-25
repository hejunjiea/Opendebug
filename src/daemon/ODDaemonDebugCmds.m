#import "ODDaemonInternal.h"
/// !dld <pid|springboard|self> <dylib 路径>：只走「新线程直接 PC=目标的 dlopen」法，不写任何代码页、
/// 不退回劫持法。牺牲进程验证首选。
NSString *cmdDirectDlopen(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count < 2) return @"用法: !dld <pid|springboard|self> <dylib 绝对路径>\n";
    NSString *who = parts[0];
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !dld <pid|springboard|self> <dylib 绝对路径>\n";
    NSString *path = [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)] componentsJoinedByString:@" "];
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    NSMutableString *log = [NSMutableString stringWithFormat:@"目标 pid=%d 路径=%@ 镜像数=%d\n", pid, path, n];
    BOOL executed = NO;
    kr = remoteDlopenDirect(task, imgs, n, path.UTF8String, log, &executed);
    if (imgs) free(imgs);
    mach_port_deallocate(mach_task_self(), task);
    [log appendFormat:@"结果：%@\n", kr == KERN_SUCCESS ? @"成功 ✅" : @"失败 ❌"];
    return log;
}

/// !call <pid|springboard|self> <镜像名> <符号> [x0 十六进制|str:文本] [x1 十六进制]
/// 诊断用：新线程 + PC=目标镜像里解析出的符号 + LR=目标的 pause + x0/x1 可控；
/// 轮询 thread_get_state 看线程死没死、PC 有没有落在 pause ⇒ 判定「新线程 + set_state + PAC 签名」这套机制本身是否成立。
NSString *cmdCall(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count < 3) return @"用法: !call <pid|springboard|self> <镜像名> <符号> [x0 十六进制|str:文本] [x1 十六进制]\n";
    NSString *who = parts[0];
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !call <pid|springboard|self> <镜像名> <符号> [x0 十六进制|str:文本] [x1 十六进制]\n";
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    uint64_t pc = remoteSymbol(task, imgs, n, parts[1].UTF8String, parts[2].UTF8String);
    uint64_t pauseAddr = remoteSymbol(task, imgs, n, "libsystem_c.dylib", "pause");
    if (imgs) free(imgs);
    NSMutableString *out = [NSMutableString stringWithFormat:@"pid=%d %@!%@ => PC=0x%llx LR=pause@0x%llx\n",
                             pid, parts[1], parts[2], pc, pauseAddr];
    if (!pc || !pauseAddr) {
        mach_port_deallocate(mach_task_self(), task);
        [out appendString:@"❌ 远端符号解析失败（镜像名/符号名拼写？）\n"];
        return out;
    }
    NSString *err = nil;
    uint64_t x0 = 0, x1 = 0;
    if (parts.count > 3) {
        NSString *a0 = parts[3];
        if ([a0 hasPrefix:@"str:"]) {
            NSString *text = [[parts subarrayWithRange:NSMakeRange(3, parts.count - 3)] componentsJoinedByString:@" "];
            text = [text substringFromIndex:4];
            x0 = remoteWriteString(task, text.UTF8String, &err);
            if (!x0) {
                mach_port_deallocate(mach_task_self(), task);
                [out appendFormat:@"❌ %@\n", err];
                return out;
            }
            [out appendFormat:@"字符串(0x%llx)=\"%@\"\n", x0, text];
        } else {
            x0 = strtoull(a0.UTF8String, NULL, 16);
        }
    }
    if (parts.count > 4 && ![parts[3] hasPrefix:@"str:"]) x1 = strtoull(parts[4].UTF8String, NULL, 16);
    [out appendFormat:@"x0=0x%llx x1=0x%llx\n", x0, x1];
    applog(@"[call] 符号解析完成 pc=0x%llx pause=0x%llx x0=0x%llx x1=0x%llx", pc, pauseAddr, x0, x1);

    thread_act_t th = MACH_PORT_NULL;
    uint64_t stackTop = 0;
    kr = remoteNewThread(task, pc, pauseAddr, x0, x1, &stackTop, &th, &err);
    if (kr != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), task);
        [out appendFormat:@"❌ %@\n", err];
        return out;
    }
    [out appendFormat:@"已起新线程 SP=0x%llx，开始轮询：\n", stackTop];
    applog(@"[call] 线程已起 th=0x%x sp=0x%llx", th, stackTop);
    BOOL parked = NO, dead = NO;
    for (int k = 0; k < 30; k++) {                  // 最多 3 秒
        usleep(100 * 1000);
        arm_thread_state64_t cur; memset(&cur, 0, sizeof(cur));
        mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
        kern_return_t gk = thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&cur, &sc);
        if (gk != KERN_SUCCESS) {
            [out appendFormat:@"%4d ms: thread_get_state=%s(%d) ⇒ 线程已死 ❌\n",
                              (k + 1) * 100, mach_error_string(gk), gk];
            dead = YES;
            break;
        }
        uint64_t nowPC = odbgStatePC(&cur);
        if (k == 0) {
            applog(@"[call] 第 1 轮 x0=0x%llx x1=0x%llx x2=0x%llx x3=0x%llx sp=0x%llx lr=0x%llx pc=0x%llx",
                   (uint64_t)cur.__x[0], (uint64_t)cur.__x[1], (uint64_t)cur.__x[2], (uint64_t)cur.__x[3],
                   (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_sp(cur),
                   (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_lr(cur), nowPC);
            [out appendFormat:@"寄存器 x0=0x%llx x1=0x%llx x2=0x%llx x3=0x%llx sp=0x%llx lr=0x%llx\n",
                              (uint64_t)cur.__x[0], (uint64_t)cur.__x[1], (uint64_t)cur.__x[2], (uint64_t)cur.__x[3],
                              (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_sp(cur),
                              (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_lr(cur)];
        }
        thread_basic_info_data_t tbi; memset(&tbi, 0, sizeof(tbi));
        mach_msg_type_number_t tic = THREAD_BASIC_INFO_COUNT;
        kern_return_t ik = thread_info(th, THREAD_BASIC_INFO, (thread_info_t)&tbi, &tic);
        BOOL atPause = odbgParkedInPause(&cur, pauseAddr);
        if (k == 0 || k == 4 || k == 9 || k == 19 || atPause) {
            [out appendFormat:@"%4d ms: 线程活着 PC=0x%llx LR=0x%llx run_state=%d %@\n",
                              (k + 1) * 100, nowPC,
                              (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_lr(cur),
                              ik == KERN_SUCCESS ? tbi.run_state : -1,
                              atPause ? @"✅ 已返回并停在 pause" : @""];
            applog(@"[call] %d ms 线程活着 pc=0x%llx run_state=%d atPause=%d", (k + 1) * 100, nowPC,
                   ik == KERN_SUCCESS ? tbi.run_state : -1, atPause ? 1 : 0);
        }
        if (atPause) { parked = YES; break; }
    }
    applog(@"[call] 轮询结束 dead=%d parked=%d", dead, parked);
    [out appendFormat:@"诊断结论：%@\n", dead ? @"线程崩溃（机制或 PAC 签名有问题，或是被调函数自身崩）❌"
                                       : (parked ? @"新线程 + set_state + PAC 签名 + 返回 pause 全部成立 ✅"
                                                 : @"线程还活着但没停在 pause（还在被调函数里）⚠️")];
    // 真机实测（1.0.123）：对这张新线程 port 调 thread_terminate 后 odebugd 立刻被内核杀掉
    // （日志里没有 💥 信号回溯、只有下一次启动横幅 ⇒ 不可捕获的 SIGKILL，多半是 EXC_GUARD）
    // ⇒ 不 terminate、也不回收线程 port：线程自己停在目标的 pause 里，随目标进程一起消失。
    mach_port_deallocate(mach_task_self(), task);
    applog(@"[call] 全部完成");
    return out;
}

/// !pth <pid|springboard|self> <dylib 路径>：只走「借目标 pthread_create + 目标 dlopen」法，不写代码页、不回退。
NSString *cmdPthreadDlopen(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count < 2) return @"用法: !pth <pid|springboard|self> <dylib 绝对路径>\n";
    NSString *who = parts[0];
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !pth <pid|springboard|self> <dylib 绝对路径>\n";
    NSString *path = [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)] componentsJoinedByString:@" "];
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    NSMutableString *log = [NSMutableString stringWithFormat:@"目标 pid=%d 路径=%@ 镜像数=%d\n", pid, path, n];
    BOOL executed = NO;
    kr = remoteDlopenPthread(task, imgs, n, path.UTF8String, log, &executed);
    if (imgs) free(imgs);
    mach_port_deallocate(mach_task_self(), task);
    applog(@"[pth] 收尾 kr=%d executed=%d", kr, executed);
    [log appendFormat:@"结果：%@\n", kr == KERN_SUCCESS ? @"成功 ✅" : @"失败 ❌"];
    return log;
}

/// !rx <pid|springboard|self> [self|target|payload|addimm|fdbug]：判定「目标能不能执行我们自己的代码页」。
/// 极小 stub = 往数据页写 canary 然后原地自旋（0x14000000 = b .）；造裸线程跑它 ⇒ 看 canary 出不出来。
///   self   先在 daemon 自己这边把 scratch 页翻成 R|X，再 mach_vm_remap 进目标（frida 的做法）
///   target 直接在目标里分配页、写码、翻 R|X（!fd 原来的做法）
NSString *cmdRxTest(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    NSString *who = parts.count > 0 ? (NSString *)parts[0] : @"";
    if (who.length == 0) return @"用法: !rx <pid|springboard|self> [self|target|payload|addimm|fdbug]\n";
    NSString *mode = parts.count > 1 ? ((NSString *)parts[1]).lowercaseString : @"self";
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !rx <pid|springboard|self> [self|target|payload|addimm|fdbug]\n";
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    NSMutableString *out = [NSMutableString stringWithFormat:@"pid=%d 模式=%@\n", pid, mode];
    const uint32_t canary = 0x0DB60002u;
    mach_vm_address_t dataAddr = 0;
    kr = mach_vm_allocate(task, &dataAddr, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) { mach_port_deallocate(mach_task_self(), task); return @"数据页分配失败\n"; }
    uint64_t zero = 0;
    mach_vm_write(task, dataAddr, (vm_offset_t)&zero, sizeof(zero));
    mach_vm_address_t dst = 0;
    kr = mach_vm_allocate(task, &dst, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) { mach_port_deallocate(mach_task_self(), task); return @"目标代码页占位分配失败\n"; }
    odbg_image_t *imgs = NULL; int n = remoteImages(task, &imgs);
    uint64_t pauseAddr = remoteSymbol(task, imgs, n, "libsystem_c.dylib", "pause");
    if (imgs) free(imgs);
    if (!pauseAddr) {   // ★ 靶子刚起来时 dyld 镜像表可能还没就绪（remoteImages 拿到 0 张）⇒ 别拿地址 0 去造线程
        mach_port_deallocate(mach_task_self(), task);
        return [NSString stringWithFormat:@"%@（镜像数=%d）：符号解析失败、靶子镜像表可能还没就绪，等 2 秒再来一次\n",
                                          @"pause 解析失败", n];
    }
    // ★ 模式 payload：完全复刻 remoteDlopenFrida 的布局（一次大分配，code/data/stack 同处一块），
    //   但 stub 只做「写两个 canary 然后原地自旋」⇒ 用来分辨「布局/thread_create 有问题」还是「stub 里的调用有问题」。
    if ([mode isEqualToString:@"payload"]) {
        mach_vm_address_t base = 0;
        kr = mach_vm_allocate(task, &base, ODBG_PAYLOAD_SIZE, VM_FLAGS_ANYWHERE);
        if (kr != KERN_SUCCESS) { mach_port_deallocate(mach_task_self(), task); return @"payload 分配失败\n"; }
        uint64_t cAddr = (uint64_t)base + ODBG_PAYLOAD_CODE_OFF;
        uint64_t dAddr = (uint64_t)base + ODBG_PAYLOAD_DATA_OFF;
        uint64_t sTop  = (uint64_t)base + ODBG_PAYLOAD_STACK_OFF + ODBG_PAYLOAD_STACK_SIZE - 16;
        uint32_t c2[64]; int n2 = 0;
        emitMov64(c2, &n2, 19, dAddr);
        emitMov64(c2, &n2, 0, (uint64_t)canary);
        emitStr64(c2, &n2, 0, 19);                     // data+0 = canary（已验证过的写法）
        emitAddImm(c2, &n2, 1, 19, 16);                // ★ 顺便验证 emitAddImm 本身
        emitMov64(c2, &n2, 0, (uint64_t)(canary + 1));
        emitStr64(c2, &n2, 0, 1);                      // data+16 = canary+1
        emitInsn(c2, &n2, 0x14000000u);                // b .
        uint8_t dpage[ODBG_DATA_BYTES]; memset(dpage, 0, sizeof(dpage));
        mach_vm_write(task, dAddr, (vm_offset_t)dpage, (mach_msg_type_number_t)sizeof(dpage));
        mach_vm_write(task, cAddr, (vm_offset_t)c2, (mach_msg_type_number_t)(n2 * 4));
        kern_return_t pk = mach_vm_protect(task, cAddr, 0x4000, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
        thread_act_t th = MACH_PORT_NULL;
        kern_return_t ck = thread_create(task, &th);
        kern_return_t sk = KERN_FAILURE;
        if (ck == KERN_SUCCESS) {
            arm_thread_state64_t ts; memset(&ts, 0, sizeof(ts));
#if __has_feature(ptrauth_calls)
            __darwin_arm_thread_state64_set_pc_fptr(ts, odbgPreSignedPC(cAddr));
            __darwin_arm_thread_state64_set_lr_fptr(ts, odbgPreSignedLR(pauseAddr));
            __darwin_arm_thread_state64_set_sp(ts, (void *)(uintptr_t)sTop);
#else
            ts.__pc = cAddr; ts.__lr = pauseAddr; ts.__sp = sTop;
#endif
            sk = thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&ts, ARM_THREAD_STATE64_COUNT);
            thread_resume(th);
        }
        [out appendFormat:@"payload 模式 base=0x%llx code=0x%llx data=0x%llx 栈顶=0x%llx protect(R|X)=%s "
                          @"thread_create=%s set_state=%s\n",
                          (uint64_t)base, cAddr, dAddr, sTop, mach_error_string(pk),
                          mach_error_string(ck), mach_error_string(sk)];
        for (int k = 0; k < 60; k++) {
            if (k) usleep(5000);
            uint32_t v0 = 0, v1 = 0;
            BOOL ok0 = vmRead(task, dAddr, &v0, 4);
            vmRead(task, dAddr + 16, &v1, 4);
            if (!ok0) { [out appendFormat:@"❌ %d ms：数据页读不到（目标已死）；此前 v0=0x%x v1=0x%x\n", (k + 1) * 5, v0, v1]; break; }
            if (v0 == canary) { [out appendFormat:@"✅ %d ms：v0=0x%x（data+0 写成功）v1=0x%x\n", (k + 1) * 5, v0, v1];
                                if (v1 == canary + 1) [out appendString:@"✅ emitAddImm 也正确（data+16 命中）\n"];
                                break; }
        }
        mach_port_deallocate(mach_task_self(), th);
        mach_port_deallocate(mach_task_self(), task);
        return out;
    }
    // ★ 模式 addimm：只换掉「已验证的 4 条指令 stub」里的一条 —— 用 emitAddImm+emitStr64 写第二、三个槽位，
    //   用来判定 emitAddImm/emitStr64 的编码到底对不对（!rx target 那套已验证的构造，其余全不变）。
    if ([mode isEqualToString:@"addimm"]) {
        uint32_t c3[64]; int n3 = 0;
        emitMov64(c3, &n3, 19, (uint64_t)dataAddr);
        emitMov64(c3, &n3, 0, (uint64_t)canary);
        emitAddImm(c3, &n3, 1, 19, 16); emitStr64(c3, &n3, 0, 1);       // data+16 = canary
        emitMov64(c3, &n3, 0, (uint64_t)(canary + 1));
        emitAddImm(c3, &n3, 1, 19, 32); emitStr64(c3, &n3, 0, 1);       // data+32 = canary+1
        emitInsn(c3, &n3, 0x14000000u);                                 // b .
        uint8_t dp[64]; memset(dp, 0, sizeof(dp));
        mach_vm_write(task, dataAddr, (vm_offset_t)dp, 64);
        mach_vm_write(task, dst, (vm_offset_t)c3, (mach_msg_type_number_t)(n3 * 4));
        kr = mach_vm_protect(task, dst, 0x4000, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
        [out appendFormat:@"addimm 模式 dst=0x%llx 写码 %d 字节、protect(R|X)=%s\n",
                          (uint64_t)dst, n3 * 4, mach_error_string(kr)];
        thread_act_t t3 = MACH_PORT_NULL; NSString *e3 = nil;
        kr = remoteNewThread2(task, (uint64_t)dst, pauseAddr, 0, (uint64_t)dataAddr, 0, 0, NULL, &t3, &e3);
        [out appendFormat:@"造线程 kr=%s %@\n", mach_error_string(kr), e3 ?: @""];
        for (int k = 0; k < 20; k++) {
            usleep(100 * 1000);
            uint32_t w0 = 0, w1 = 0;
            BOOL ok0 = vmRead(task, dataAddr + 16, &w0, 4);
            vmRead(task, dataAddr + 32, &w1, 4);
            if (!ok0) { [out appendFormat:@"❌ %d ms：读不到（目标已死）\n", (k + 1) * 100]; break; }
            if (w0 == canary) { [out appendFormat:@"✅ %d ms：data+16=0x%x（emitAddImm+emitStr64 正确）data+32=0x%x\n",
                                               (k + 1) * 100, w0, w1]; break; }
        }
        mach_port_deallocate(mach_task_self(), t3);
        mach_port_deallocate(mach_task_self(), task);
        return out;
    }
    // ★ 模式 fdbug：用 `!rx target` 已经验证过的构造（独立代码页/数据页 + remoteNewThread2 + LR=目标真实 pause）
    //   去跑 `!fd` 的**整份 stub** ⇒ 分辨「stub 编码有问题」还是「!fd 那套构造/LR 有问题」。
    if ([mode isEqualToString:@"fdbug"]) {
        odbg_image_t *im2 = NULL; int n2 = remoteImages(task, &im2);
        uint64_t dlopenAddr = remoteSymbol(task, im2, n2, "libdyld.dylib", "dlopen");
        uint64_t pcfAddr    = remoteSymbol(task, im2, n2, "libsystem_pthread.dylib", "pthread_create_from_mach_thread");
        uint64_t pexitAddr  = remoteSymbol(task, im2, n2, "libsystem_pthread.dylib", "pthread_exit");
        [out appendFormat:@"符号 dlopen=0x%llx pcfmt=0x%llx pthread_exit=0x%llx pause=0x%llx\n",
                          dlopenAddr, pcfAddr, pexitAddr, pauseAddr];
        uint8_t dp[ODBG_DATA_BYTES]; memset(dp, 0, sizeof(dp));
        const char *dpath = "/var/mobile/odbgprobe.dylib";
        memcpy(dp + ODBG_D_PATH, dpath, strlen(dpath) + 1);
        mach_vm_write(task, dataAddr, (vm_offset_t)dp, (mach_msg_type_number_t)sizeof(dp));
        uint32_t c4[1024]; uint64_t rAddr = 0, pAddr = 0;
        uint64_t derrAddr = 0;   // 同上：dlerror 会在目标的新线程上把进程打死，不调用
        if (im2) free(im2);
        int n4 = odbgBuildFridaStub(c4, (uint64_t)dst, (uint64_t)dataAddr, 0x0DB60001u, pcfAddr,
                                    dlopenAddr, pexitAddr, derrAddr, pauseAddr, &rAddr, &pAddr);
        mach_vm_write(task, dst, (vm_offset_t)c4, (mach_msg_type_number_t)(n4 * 4));
        kr = mach_vm_protect(task, dst, 0x4000, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
        [out appendFormat:@"fdbug 模式 dst=0x%llx 写码 %d 字节 routine=0x%llx park=0x%llx protect(R|X)=%s\n",
                          (uint64_t)dst, n4 * 4, rAddr, pAddr, mach_error_string(kr)];
        thread_act_t t4 = MACH_PORT_NULL; NSString *e4 = nil;
        kr = remoteNewThread2(task, (uint64_t)dst, pauseAddr, 0, (uint64_t)dataAddr, 0, 0, NULL, &t4, &e4);
        [out appendFormat:@"造线程（LR=真 pause）kr=%s %@\n", mach_error_string(kr), e4 ?: @""];
        for (int k = 0; k < 30; k++) {
            usleep(100 * 1000);
            uint64_t cv = 0, dv = 0; uint32_t pv = 0;
            BOOL ok = vmRead(task, (uint64_t)dataAddr + ODBG_D_ENTRY_HIT, &cv, 8);
            vmRead(task, (uint64_t)dataAddr + ODBG_D_PTHREAD_RC, &pv, 4);
            vmRead(task, (uint64_t)dataAddr + ODBG_D_DLOPEN_RC, &dv, 8);
            if (!ok) { [out appendFormat:@"❌ %d ms：数据页读不到（目标已死）\n", (k + 1) * 100]; break; }
            if (cv) { [out appendFormat:@"✅ %d ms：canary=0x%llx ⇒ 整份 stub 跑到过了（pthread rc=%u dlopen=0x%llx）\n",
                                               (k + 1) * 100, cv, pv, dv];
                      if (dv) [out appendString:@"✅ dlopen 成功 ⇒ frida 式注入成功\n"];
                      break; }
        }
        mach_port_deallocate(mach_task_self(), t4);
        mach_port_deallocate(mach_task_self(), task);
        return out;
    }
    uint32_t code[256]; int cn = 0;
    emitMov64(code, &cn, 19, (uint64_t)dataAddr);
    emitMov64(code, &cn, 0, (uint64_t)canary);
    emitStr64(code, &cn, 0, 19);
    code[cn++] = 0x14000000u;                       // b .（原地自旋）
    if ([mode isEqualToString:@"target"]) {
        mach_vm_write(task, dst, (vm_offset_t)code, (mach_msg_type_number_t)(cn * 4));
        kr = mach_vm_protect(task, dst, 0x4000, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
        [out appendFormat:@"目标内建页 dst=0x%llx 写码 %d 字节、protect(R|X)=%s\n",
                          (uint64_t)dst, cn * 4, mach_error_string(kr)];
    } else {
        mach_vm_address_t scratch = 0;
        kr = mach_vm_allocate(mach_task_self(), &scratch, 0x4000, VM_FLAGS_ANYWHERE);
        if (kr != KERN_SUCCESS) { mach_port_deallocate(mach_task_self(), task); return @"daemon scratch 分配失败\n"; }
        mach_vm_write(mach_task_self(), scratch, (vm_offset_t)code, (mach_msg_type_number_t)(cn * 4));
        kr = mach_vm_protect(mach_task_self(), scratch, 0x4000, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
        [out appendFormat:@"daemon 自建 scratch=0x%llx 写码 %d 字节、protect(R|X)=%s\n",
                          (uint64_t)scratch, cn * 4, mach_error_string(kr)];
        vm_prot_t cur = 0, max = 0;
        vm_address_t dstAddr = (vm_address_t)dst;
        kr = vm_remap(task, &dstAddr, 0x4000, 0, VM_FLAGS_OVERWRITE, mach_task_self(), (vm_address_t)scratch,
                      FALSE, &cur, &max, VM_INHERIT_COPY);
        dst = (mach_vm_address_t)dstAddr;
        [out appendFormat:@"vm_remap 进目标 dst=0x%llx kr=%s cur=%d max=%d\n",
                          (uint64_t)dst, mach_error_string(kr), cur, max];
        if (kr != KERN_SUCCESS) { mach_port_deallocate(mach_task_self(), task); return out; }
    }
    thread_act_t th = MACH_PORT_NULL; NSString *err = nil;
    kr = remoteNewThread2(task, (uint64_t)dst, pauseAddr, 0, (uint64_t)dataAddr, 0, 0, NULL, &th, &err);
    [out appendFormat:@"造裸线程 PC=0x%llx LR=pause@0x%llx：kr=%s %@\n",
                      (uint64_t)dst, pauseAddr, mach_error_string(kr), err ?: @""];
    for (int k = 0; k < 30; k++) {
        usleep(100 * 1000);
        uint32_t v = 0;
        BOOL ok = vmRead(task, dataAddr, &v, sizeof(v));
        if (!ok) { [out appendFormat:@"❌ %d ms：数据页读不到（目标可能已死）\n", (k + 1) * 100]; break; }
        if (v == canary) { [out appendFormat:@"✅ %d ms：canary=0x%x 出现 ⇒ 目标执行了我们自己的代码页！\n", (k + 1) * 100, v]; break; }
        if (k == 9 || k == 29) {
            arm_thread_state64_t cur; memset(&cur, 0, sizeof(cur));
            mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
            kern_return_t gk = thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&cur, &sc);
            [out appendFormat:@"%d ms：canary=0x%x 裸线程=%@\n", (k + 1) * 100, v,
                              gk == KERN_SUCCESS ? [NSString stringWithFormat:@"活着 PC=0x%llx", odbgStatePC(&cur)]
                                                 : [NSString stringWithFormat:@"已死(%s)", mach_error_string(gk)]];
        }
    }
    mach_port_deallocate(mach_task_self(), th);
    mach_port_deallocate(mach_task_self(), task);
    return out;
}

NSString *cmdImages(NSString *arg) {
    NSArray *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count == 0 || ((NSString *)parts[0]).length == 0) return @"用法: !imgs <pid|springboard> [过滤词]\n";
    NSString *who = parts[0];
    NSString *filter = parts.count > 1 ? (NSString *)parts[1] : @"";
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !imgs <pid|springboard> [过滤词]（pid 必须是数字）\n";
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    if (n < 0) { mach_port_deallocate(mach_task_self(), task); return @"读不到远端镜像表\n"; }
    NSMutableString *out = [NSMutableString stringWithFormat:@"pid=%d 镜像数=%d\n", pid, n];
    int shown = 0;
    for (int i = 0; i < n && shown < 600; i++) {
        NSString *p = @(imgs[i].path);
        if (filter.length && ![p localizedCaseInsensitiveContainsString:filter]) continue;
        [out appendFormat:@"  %3d 0x%llx %@\n", i, imgs[i].loadAddr, p];
        shown++;
    }
    free(imgs);
    mach_port_deallocate(mach_task_self(), task);
    if (!shown) [out appendFormat:@"（没有匹配 “%@” 的镜像）\n", filter];
    return out;
}

/// !re 的跨进程部分只提供模块取证；对象和视图检查必须在已注入目标的 4321 内执行。
NSString *cmdRE(NSString *arg) {
    NSString *value = trim(arg);
    NSRange separator = [value rangeOfString:@" "];
    NSString *subcommand = separator.location == NSNotFound ? value : [value substringToIndex:separator.location];
    NSString *rest = separator.location == NSNotFound ? @"" : trim([value substringFromIndex:separator.location + 1]);
    if ([subcommand.lowercaseString isEqualToString:@"module"]) {
        if (!rest.length) return @"用法: !re module <pid|springboard> [过滤词]\n";
        return [@"[re.module]\n" stringByAppendingString:cmdImages(rest)];
    }
    return @"4322 的 !re 只提供跨进程 module 取证。\n"
           @"需要 classes/class/ivars/vc/selector/snapshot 时，请把 ODebug 注入目标进程后用 4321。\n"
           @"例: !re module springboard TrollOpen\n";
}

NSString *odbgJSONText(NSDictionary *value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value
        options:NSJSONWritingSortedKeys error:NULL];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
}

NSString *cmdReplica(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSString *action = parts.count ? parts[0].lowercaseString : @"status";
    NSString *error = nil;
    if ([action isEqualToString:@"status"]) {
        return [odbgJSONText(ODReplicaStatus(gJbroot)) stringByAppendingString:@"\n"];
    }
    if ([action isEqualToString:@"begin"]) {
        if (parts.count < 3) {
            return @"用法: !replica begin <名称> <文件路径> [文件路径...]\n";
        }
        NSArray<NSString *> *paths = [parts subarrayWithRange:NSMakeRange(2, parts.count - 2)];
        NSDictionary *manifest = ODReplicaSnapshotPaths(parts[1], paths, gJbroot, &error);
        return manifest
            ? [[odbgJSONText(manifest) stringByAppendingString:@"\n"] mutableCopy]
            : [NSString stringWithFormat:@"❌ %@\n", error ?: @"snapshot failed"];
    }
    if ([action isEqualToString:@"quarantine"]) {
        NSString *detail = nil;
        NSDictionary *manifest = ODReplicaQuarantine(gJbroot, &detail, &error);
        return manifest
            ? [NSString stringWithFormat:@"✅ %@\n%@\n", detail ?: @"quarantined",
               odbgJSONText(manifest)]
            : [NSString stringWithFormat:@"❌ %@\n", error ?: @"quarantine failed"];
    }
    if ([action isEqualToString:@"finish"] || [action isEqualToString:@"activate"]) {
        NSDictionary *manifest = ODReplicaMarkActive(gJbroot, &error);
        return manifest
            ? [NSString stringWithFormat:@"✅ replica active\n%@\n", odbgJSONText(manifest)]
            : [NSString stringWithFormat:@"❌ %@\n", error ?: @"activate failed"];
    }
    if ([action isEqualToString:@"rollback"]) {
        NSString *detail = nil;
        NSDictionary *manifest = ODReplicaRollback(gJbroot, &detail, &error);
        return manifest
            ? [NSString stringWithFormat:@"✅ %@\n%@\n", detail ?: @"rolled back",
               odbgJSONText(manifest)]
            : [NSString stringWithFormat:@"❌ %@\n", error ?: @"rollback failed"];
    }
    return @"用法: !replica status | begin <名称> <路径...> | finish | quarantine | rollback\n";
}

NSString *cmdRescue(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSString *action = parts.count ? parts[0].lowercaseString : @"diagnose";
    NSString *error = nil;
    if ([action isEqualToString:@"diagnose"] || [action isEqualToString:@"status"]) {
        return [odbgJSONText(ODRescueDiagnose(gJbroot)) stringByAppendingString:@"\n"];
    }
    if ([action isEqualToString:@"plan"]) {
        NSString *planAction = parts.count > 1 ? parts[1] : @"";
        NSDictionary *plan = ODRescueCreatePlan(gJbroot, planAction, &error);
        return plan
            ? [NSString stringWithFormat:@"✅ rescue plan 已创建\n%@\n",
               odbgJSONText(plan)]
            : [NSString stringWithFormat:@"❌ %@\n", error ?: @"plan failed"];
    }
    if ([action isEqualToString:@"apply"]) {
        if (parts.count < 2) return @"用法: !rescue apply <plan-id>\n";
        NSString *detail = nil;
        NSDictionary *plan = ODRescueApplyPlan(gJbroot, parts[1], &detail, &error);
        if (!plan) return [NSString stringWithFormat:@"❌ %@\n", error ?: @"apply failed"];
        NSString *rebootDetail = nil;
        int rc = spawnUserspaceReboot(&rebootDetail);
        return [NSString stringWithFormat:
            @"%@ rescue plan %@ 已执行: %@\n%@\n%@\n",
            rc == 0 ? @"✅" : @"⚠️", parts[1], detail ?: @"",
            odbgJSONText(plan), rebootDetail ?: @"reboot not started"];
    }
    return @"用法: !rescue diagnose|status | plan layout|quarantine|rollback|safe | apply <plan-id>\n";
}

/// !sym <pid|springboard> <镜像片段> <符号> —— 诊断远端符号地址解析（PAC/偏移）
NSString *cmdSym(NSString *arg) {
    NSArray *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count < 3) return @"用法: !sym <pid|springboard> <镜像片段> <符号>\n";
    NSString *who = parts[0], *img = parts[1], *sym = parts[2];
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard") : (pid_t)atoi(who.UTF8String);
    if (pid <= 0) return @"用法: !sym <pid|springboard> <镜像片段> <符号>（pid 必须是数字）\n";
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    if (n < 0) { mach_port_deallocate(mach_task_self(), task); return @"读不到远端镜像表\n"; }
    NSMutableString *out = [NSMutableString string];
    void *ls = dlsym(RTLD_DEFAULT, sym.UTF8String);
    [out appendFormat:@"本地 dlsym(%@) = %p（剥离后 0x%llx）\n", sym, ls, ls ? stripPAC((uint64_t)(uintptr_t)ls) : 0ULL];
    uint64_t remote = remoteSymbol(task, imgs, n, img.UTF8String, sym.UTF8String);
    [out appendFormat:@"远端解析 = 0x%llx\n", remote];
    if (remote) {
        uint32_t w = 0;
        if (vmRead(task, remote, &w, 4)) [out appendFormat:@"该地址前 4 字节 = 0x%08x\n", w];
        else [out appendString:@"该地址不可读\n"];
    }
    free(imgs);
    mach_port_deallocate(mach_task_self(), task);
    return out;
}

/// !exec <pid|springboard> —— 远端执行探针：造一个裸线程，只让它写一个哨兵值再自旋。
