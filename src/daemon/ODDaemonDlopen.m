#import "ODDaemonInternal.h"
#pragma mark - 诊断：新线程直调目标里的任意符号（!call）
/// 在目标进程分配一页并写入字符串，返回远端地址（失败返回 0）
uint64_t remoteWriteString(task_t task, const char *str, NSString **err) {
    mach_vm_address_t addr = 0;
    kern_return_t kr = mach_vm_allocate(task, &addr, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        if (err) *err = [NSString stringWithFormat:@"分配字符串页失败：%s", mach_error_string(kr)];
        return 0;
    }
    size_t len = strlen(str) + 1;
    if (len > 4000) len = 4000;
    kr = mach_vm_write(task, addr, (vm_offset_t)str, (mach_msg_type_number_t)len);
    if (kr != KERN_SUCCESS) {
        if (err) *err = [NSString stringWithFormat:@"写字符串失败：%s", mach_error_string(kr)];
        return 0;
    }
    return (uint64_t)addr;
}

/// 在目标进程造一个新线程：PC/LR 按 PAC 约定签名，x0/x1 由调用者给定，SP 用新分配的栈
kern_return_t remoteNewThread2(task_t task, uint64_t pcAddr, uint64_t lrAddr,
                                      uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3,
                                      uint64_t *stackTopOut, thread_act_t *outTh, NSString **err) {
    mach_vm_address_t stack = 0;
    kern_return_t kr = mach_vm_allocate(task, &stack, 0x40000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        if (err) *err = [NSString stringWithFormat:@"分配栈失败：%s", mach_error_string(kr)];
        return kr;
    }
    uint64_t stackTop = ((uint64_t)stack + 0x40000 - 16) & ~0xFULL;
    thread_act_t th = MACH_PORT_NULL;
    kr = thread_create(task, &th);
    if (kr != KERN_SUCCESS) {
        if (err) *err = [NSString stringWithFormat:@"thread_create 失败：%s", mach_error_string(kr)];
        return kr;
    }
    arm_thread_state64_t ts; memset(&ts, 0, sizeof(ts));
#if __has_feature(ptrauth_calls)
    __darwin_arm_thread_state64_set_pc_fptr(ts, odbgPreSignedPC(pcAddr));
    __darwin_arm_thread_state64_set_lr_fptr(ts, odbgPreSignedLR(lrAddr));
    __darwin_arm_thread_state64_set_sp(ts, (void *)(uintptr_t)stackTop);
#else
    ts.__pc = pcAddr; ts.__lr = lrAddr; ts.__sp = stackTop;
#endif
    ts.__x[0] = x0;
    ts.__x[1] = x1;
    ts.__x[2] = x2;
    ts.__x[3] = x3;
    kr = thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&ts, ARM_THREAD_STATE64_COUNT);
    if (kr != KERN_SUCCESS) {
        if (err) *err = [NSString stringWithFormat:@"thread_set_state 失败：%s", mach_error_string(kr)];
        thread_terminate(th);
        mach_port_deallocate(mach_task_self(), th);
        return kr;
    }
    thread_resume(th);
    if (stackTopOut) *stackTopOut = stackTop;
    *outTh = th;
    return KERN_SUCCESS;
}

kern_return_t remoteNewThread(task_t task, uint64_t pcAddr, uint64_t lrAddr,
                                     uint64_t x0, uint64_t x1, uint64_t *stackTopOut,
                                     thread_act_t *outTh, NSString **err) {
    return remoteNewThread2(task, pcAddr, lrAddr, x0, x1, 0, 0, stackTopOut, outTh, err);
}

/// 「返回值落到 pause」的判定：线程跑完我们的调用后停在 pause 内部时，PC 落在 libsystem_kernel 的
/// 系统调用桩上（不在 pause 自己那段），只有 LR 还在 pause 体内（实测 LR = pause+0x2C）⇒ 用 LR 判断。
BOOL odbgParkedInPause(arm_thread_state64_t *st, uint64_t pauseAddr) {
    uint64_t lr = (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_lr(*st);
    return (lr >= pauseAddr && lr < pauseAddr + 0x400);
}

uint64_t odbgStatePC(arm_thread_state64_t *st) {
#if __has_feature(ptrauth_calls) && defined(__LP64__)
    return (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_pc(*st);   // 官方访问器，跨进程 PAC 也能还原
#else
    return (uint64_t)(uintptr_t)st->__pc;
#endif
}

/// ★★ 「借目标自己的 pthread_create + 目标自己的 dlopen」法（完全不写代码页，也不需要用户态窗口）：
///   裸线程（寄存器齐全）调 pthread_create(&slot, NULL, dlopen, 路径) —— 新线程是**正规 pthread**（libpthread
///   会建好 TLS、栈、pthread_t），它调用 dlopen(路径, x1 残留值)；dlopen 返回后 pthread 正常退出。
///   风险：_pthread_start 调 start_routine 时只保证 x0=参数，x1（dlopen 的 mode）是残留值 ⇒ 可能被当成 RTLD_NOLOAD。
kern_return_t remoteDlopenPthread(task_t task, odbg_image_t *imgs, int n, const char *path,
                                         NSMutableString *log, BOOL *executed) {
    *executed = NO;
    uint64_t pcreate = remoteSymbol(task, imgs, n, "libsystem_pthread.dylib", "pthread_create");
    uint64_t dlopenAddr = remoteSymbol(task, imgs, n, "libdyld.dylib", "dlopen");
    uint64_t pauseAddr  = remoteSymbol(task, imgs, n, "libsystem_c.dylib", "pause");
    if (!pcreate || !dlopenAddr || !pauseAddr) {
        [log appendFormat:@"[pth] 远端符号缺失：pthread_create=0x%llx dlopen=0x%llx pause=0x%llx\n",
                          pcreate, dlopenAddr, pauseAddr];
        return KERN_FAILURE;
    }
    mach_vm_address_t data = 0;
    kern_return_t kr = mach_vm_allocate(task, &data, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[pth] 数据页分配失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    size_t plen = strlen(path) + 1;
    if (plen > 3000) plen = 3000;
    kr = mach_vm_write(task, data, (vm_offset_t)path, (mach_msg_type_number_t)plen);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[pth] 写路径失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    uint64_t zero = 0;
    mach_vm_write(task, data + 0x1000 - 16, (vm_offset_t)&zero, (mach_msg_type_number_t)sizeof(zero));
    uint64_t slotAddr = data + 0x1000 - 16;           // pthread_t 输出槽

    thread_act_t th = MACH_PORT_NULL;
    uint64_t stackTop = 0;
    NSString *err = nil;
    kr = remoteNewThread2(task, pcreate, pauseAddr, slotAddr, 0, dlopenAddr, (uint64_t)data,
                          &stackTop, &th, &err);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[pth] %@\n", err];
        return kr;
    }
    [log appendFormat:@"[pth] 裸线程 PC=pthread_create@0x%llx x0=&slot(0x%llx) x1=0 x2=dlopen@0x%llx "
                      @"x3=路径(0x%llx) LR=pause@0x%llx SP=0x%llx\n",
                      pcreate, slotAddr, dlopenAddr, (uint64_t)data, pauseAddr, stackTop];

    const char *leaf = strrchr(path, '/');
    leaf = leaf ? leaf + 1 : path;
    BOOL injected = NO;
    for (int k = 0; k < 120 && !injected; k++) {
        usleep(100 * 1000);
        odbg_image_t *i2 = NULL;
        int n2 = remoteImages(task, &i2);
        for (int j = 0; j < n2; j++) if (strstr(i2[j].path, leaf)) { injected = YES; break; }
        if (i2) free(i2);
        if (!injected && (k == 4 || k == 19 || k == 59)) {
            uint64_t slotVal = 0;
            BOOL slotOK = vmRead(task, slotAddr, &slotVal, sizeof(slotVal));
            arm_thread_state64_t cur; memset(&cur, 0, sizeof(cur));
            mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
            kern_return_t gk = thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&cur, &sc);
            [log appendFormat:@"[pth] %d ms：pthread_t 槽=0x%llx(%@) 裸线程 %@\n",
                              (k + 1) * 100, slotVal, (slotOK && slotVal) ? @"已创建 ⇒ pthread_create 跑通" : @"还是 0",
                              gk == KERN_SUCCESS
                                ? [NSString stringWithFormat:@"活着 PC=0x%llx LR=0x%llx", odbgStatePC(&cur),
                                     (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_lr(cur)]
                                : [NSString stringWithFormat:@"已死(%s)", mach_error_string(gk)]];
        }
    }
    if (injected) {
        *executed = YES;
        [log appendString:@"[pth] ✅ 注入成功（裸线程 → 目标的 pthread_create → 目标的 dlopen）\n"];
    } else {
        [log appendString:@"[pth] ❌ 镜像表里没出现该 dylib\n"];
    }
    mach_port_deallocate(mach_task_self(), th);
    return injected ? KERN_SUCCESS : KERN_FAILURE;
}

kern_return_t remoteDlopenHijack(task_t task, const char *path, NSString **detail) {
    kern_return_t kr = KERN_FAILURE;
    NSMutableString *log = [NSMutableString string];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    if (n <= 0) { *detail = @"读不到远端镜像表（remoteImages 失败）"; return KERN_FAILURE; }
    const char *leaf = strrchr(path, '/');
    leaf = leaf ? leaf + 1 : path;
    for (int i = 0; i < n; i++)
        if (strstr(imgs[i].path, leaf)) {
            [log appendFormat:@"该 dylib 已在镜像表里（%@），无需注入\n", @(imgs[i].path)];
            *detail = log;
            free(imgs);
            return KERN_SUCCESS;
        }
    // ★ 只执行已经签好名的代码（共享缓存里的 dlopen）。匿名页取指会被内核按 W^X/签名判死，
    //   所以这里不再写 shellcode，而是劫持目标已有线程、把 PC 换成 dlopen（用 SDK 访问器按 PAC 约定签名）。
    uint64_t dlopenAddr = remoteSymbol(task, imgs, n, "libdyld.dylib", "dlopen");
    uint64_t pauseAddr  = remoteSymbol(task, imgs, n, "libsystem_c.dylib", "pause");
    if (!dlopenAddr) { *detail = @"定位不到远端 dlopen"; free(imgs); return KERN_FAILURE; }
    // ★ LR 必须是「我们自己解析出来的裸地址」。绝不能把 thread_get_state 读回来的 __opaque_pc/__opaque_lr
    //   直接喂给 ptrauth_sign_unauthenticated：那是内核签过名的值（鉴别符是 "pc"/"lr"），
    //   而 sign_unauthenticated 内部会先按（function_pointer, 0）验证一次 ⇒ 鉴别符不匹配 ⇒ 命中
    //   auth-trap（autiza + brk #0xc470）⇒ daemon 当场 SIGBUS（真机实测 odebugd.m:579 崩过一次）。
    if (!pauseAddr) { *detail = @"定位不到远端 pause（LR 停车点）"; free(imgs); return KERN_FAILURE; }
    // ★ 只挑「PC 不在 libsystem_kernel 里」的 RUNNING 线程。实测教训：抓到 run_state=RUNNING 的线程 12、
    //   set_state 也 successful，但 origPC 落在 libsystem_kernel（syscall 桩 / svc 附近）⇒ 线程其实已经陷进
    //   内核，返回时走内核栈帧、忽略我们写进 pcb 的 PC ⇒ 注入无声失败（线程也没停在 pause）。所以要用 PC
    //   把「真的在用户态跑代码」的窗口和「在 syscall 桩上」的窗口区分开。上界用「比 skBase 大的最小镜像基址」近似。
    uint64_t skBase = 0, skEnd = 0;
    for (int i = 0; i < n; i++) if (strstr(imgs[i].path, "libsystem_kernel")) { skBase = imgs[i].loadAddr; break; }
    if (skBase) {
        uint64_t best = 0;
        for (int i = 0; i < n; i++) { uint64_t b = imgs[i].loadAddr; if (b > skBase && (best == 0 || b < best)) best = b; }
        skEnd = best ? best : skBase + 0x40000;
    }
    [log appendFormat:@"dlopen@0x%llx pause@0x%llx (imgs=%d) libsystem_kernel=0x%llx-0x%llx\n",
                     dlopenAddr, pauseAddr, n, skBase, skEnd];
    mach_vm_size_t psz = strlen(path) + 1;
    mach_vm_address_t pathAddr = 0;
    kr = mach_vm_allocate(task, &pathAddr, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) { *detail = @"分配远端路径内存失败"; free(imgs); return kr; }
    mach_vm_write(task, pathAddr, (vm_offset_t)path, (mach_msg_type_number_t)psz);
    thread_act_array_t list = NULL;
    mach_msg_type_number_t cnt = 0;
    kr = task_threads(task, &list, &cnt);
    if (kr != KERN_SUCCESS || cnt == 0) { *detail = @"task_threads 失败"; free(imgs); return kr; }
    [log appendFormat:@"线程数=%d\n", cnt];
    // ★ 只挑「正在用户态运行」的线程（run_state=RUNNING）。阻塞在 syscall 里的线程（WAITING）
    //   改 PC 根本不会被执行（内核按 syscall 返回路径走），而且改它的状态容易把目标弄死。
    //   真机已验证：忙循环（始终用户态）的线程一劫持就成。
    // ★ 只挑「正在用户态运行」（run_state=RUNNING）的线程。实测结论：
    //   阻塞在 syscall 里的线程（WAITING）靠 thread_set_state 改 PC 是劫持不了的——内核按 syscall
    //   返回路径走，线程保存状态里的 PC 不生效；连 thread_abort() 把 syscall 打断也没用
    //   （真机实测 abort=(os/kern) successful，但写进去的 PC 依旧不执行、目标进程还活着）。
    //   所以改成「轮询等一个用户态窗口」：目标任何一瞬间在用户态执行（Darwin 通知、定时器、触摸、
    //   动画…）都能被我们抓住并劫持。SpringBoard 空闲时 17 个线程全 WAITING ⇒ 需要外部制造活动
    //   （点亮/触摸屏幕，或者等它自己的定时器醒来）。忙循环线程（始终用户态）则是立刻成功。
    for (mach_msg_type_number_t i = 0; i < cnt && i < 2048; i++) {
        thread_basic_info_data_t tbi; mach_msg_type_number_t tc = THREAD_BASIC_INFO_COUNT;
        int rs = -1;
        if (thread_info(list[i], THREAD_BASIC_INFO, (thread_info_t)&tbi, &tc) == KERN_SUCCESS) rs = tbi.run_state;
        [log appendFormat:@"  线程 %d run_state=%d%@\n", i, rs, rs == TH_STATE_RUNNING ? @" (用户态运行中 ✓)" : @" (阻塞在 syscall)"];
    }
    BOOL injected = NO;
    uint32_t waited = 0;
    for (int round = 0; round < 3600 && !injected; round++) {     // 最多等 ~180 秒抓一个用户态窗口
        thread_act_array_t cur = NULL; mach_msg_type_number_t curn = 0;
        if (task_threads(task, &cur, &curn) != KERN_SUCCESS) break;
        int pick = -1;
        int nRun = 0, nStub = 0;
        for (mach_msg_type_number_t i = 0; i < curn; i++) {
            thread_basic_info_data_t tbi; mach_msg_type_number_t tc = THREAD_BASIC_INFO_COUNT;
            if (thread_info(cur[i], THREAD_BASIC_INFO, (thread_info_t)&tbi, &tc) != KERN_SUCCESS
                || tbi.run_state != TH_STATE_RUNNING) continue;
            nRun++;
            arm_thread_state64_t ts; memset(&ts, 0, sizeof(ts));
            mach_msg_type_number_t tsc = ARM_THREAD_STATE64_COUNT;
            if (thread_get_state(cur[i], ARM_THREAD_STATE64, (thread_state_t)&ts, &tsc) != KERN_SUCCESS) continue;
            uint64_t pc = stripPAC(ODBG_PC_FIELD(ts));
            if (skBase && pc >= skBase && pc < skEnd) { nStub++; continue; }   // 在 syscall 桩上 ⇒ 劫持无效
            pick = (int)i; break;
        }
        if (pick < 0) {
            if (round == 0 || round % 50 == 0)
                [log appendFormat:@"  等用户态窗口…（第 %d 轮，%u 个线程全阻塞 / RUNNING=%d 但都落在 syscall 桩上=%d）\n",
                                 round, curn, nRun, nStub];
            for (mach_msg_type_number_t i = 0; i < curn; i++) mach_port_deallocate(mach_task_self(), cur[i]);
            vm_deallocate(mach_task_self(), (vm_address_t)cur, curn * sizeof(thread_act_t));
            usleep(50 * 1000);      // 20Hz 采样：SB 的用户态窗口可能只有几十毫秒，采样越密越容易抓到
            waited++;
            continue;
        }
        [log appendFormat:@"★ 第 %d 轮抓到用户态线程 %d/%u\n", round, pick, curn];
        thread_act_t th = cur[pick];
        if (thread_suspend(th) != KERN_SUCCESS) {
            for (mach_msg_type_number_t i = 0; i < curn; i++) mach_port_deallocate(mach_task_self(), cur[i]);
            vm_deallocate(mach_task_self(), (vm_address_t)cur, curn * sizeof(thread_act_t));
            usleep(100 * 1000);
            continue;
        }
        arm_thread_state64_t st; memset(&st, 0, sizeof(st));
        mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
        if (thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, &sc) != KERN_SUCCESS) {
            thread_resume(th);
            for (mach_msg_type_number_t i = 0; i < curn; i++) mach_port_deallocate(mach_task_self(), cur[i]);
            vm_deallocate(mach_task_self(), (vm_address_t)cur, curn * sizeof(thread_act_t));
            usleep(100 * 1000);
            continue;
        }
#if __has_feature(ptrauth_calls)
        uint64_t origPC = (uint64_t)(uintptr_t)st.__opaque_pc;
#else
        uint64_t origPC = (uint64_t)(uintptr_t)st.__pc;
#endif
        arm_thread_state64_t ns = st;
        ns.__x[0] = (uint64_t)pathAddr;      // dlopen(path, ...)
        ns.__x[1] = 3;                        // RTLD_NOW|RTLD_GLOBAL
#if __has_feature(ptrauth_calls)
        __darwin_arm_thread_state64_set_pc_fptr(ns, odbgPreSignedPC(dlopenAddr));
        // LR 设成远端 pause：dlopen 返回后线程停在 libsystem_c 里（保持原栈原 TLS），我们轮询到结果
        // 之后再把保存的原状态写回，线程不丢；顺带能读一下它的 x0（dlopen 返回值）。
        __darwin_arm_thread_state64_set_lr_fptr(ns, odbgPreSignedLR(pauseAddr));
#else
        ns.__pc = dlopenAddr; ns.__lr = origPC;
#endif
        uint64_t parkedField = ODBG_PC_FIELD(ns);  // 我们写进去的 PC 字段形态（纯整数比较用，不做 PAC 运算）
        kern_return_t sk = thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&ns, ARM_THREAD_STATE64_COUNT);
        thread_resume(th);
        [log appendFormat:@"劫持线程 %d/%u set_state=%s origPC=0x%llx\n", pick, curn, mach_error_string(sk), origPC];
        for (int k = 0; k < 45 && !injected; k++) {   // 最多 ~9 秒：jb 里 dlopen 一个 dylib 可能很慢
            usleep(200 * 1000);
            odbg_image_t *i2 = NULL;
            int n2 = remoteImages(task, &i2);
            for (int j = 0; j < n2; j++)
                if (strstr(i2[j].path, leaf)) { injected = YES; break; }
            if (i2) free(i2);
        }
        if (injected) {
            arm_thread_state64_t now; memset(&now, 0, sizeof(now));
            mach_msg_type_number_t nc = ARM_THREAD_STATE64_COUNT;
            uint64_t ret = 0;
            if (thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&now, &nc) == KERN_SUCCESS)
                ret = (uint64_t)now.__x[0];
            [log appendFormat:@"✅ 线程 %d 成功 dlopen（x0≈dlopen 返回值=0x%llx）\n", pick, ret];
            // 把停在 pause 里的线程收回原处（dlopen 已经完成，线程不再丢）
            thread_suspend(th);
            thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, ARM_THREAD_STATE64_COUNT);
            thread_resume(th);
        } else {
            // 没跑起来 —— ★ 绝不能无条件恢复：如果线程此刻还在 dlopen 里，把状态改回去会把 dyld 锁
            //   带进死锁（后面所有 dlopen 都永远 WAITING：真机实测第二轮 2 个线程 run_state=3）。
            //   只在它明确停在 pause（dlopen 已正常返回）时才恢复。
            arm_thread_state64_t q; memset(&q, 0, sizeof(q));
            mach_msg_type_number_t qc = ARM_THREAD_STATE64_COUNT;
            BOOL atPause = NO, backInStub = NO;
            if (thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&q, &qc) == KERN_SUCCESS) {
                atPause = (ODBG_PC_FIELD(q) == parkedField);
                uint64_t qpc = stripPAC(ODBG_PC_FIELD(q));
                backInStub = (skBase && qpc >= skBase && qpc < skEnd);
            }
            if (atPause || backInStub) {
                // 已停在 pause（dlopen 正常返回）／PC 回到 syscall 桩（说明我们写的 PC 压根没生效）⇒ 都可以安全还原
                [log appendFormat:@"  线程 %d %@ ⇒ 还原状态，继续等下一个窗口\n", pick,
                                 atPause ? @"停在 pause" : @"PC 回到 syscall 桩（写入未生效）"];
                thread_suspend(th);
                thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, ARM_THREAD_STATE64_COUNT);
                thread_resume(th);
            } else {
                [log appendFormat:@"⚠️ 线程 %d 未停在 pause 且 PC 不在 syscall 桩（可能还在 dlopen 中），保持不动、不再试其它线程\n", pick];
                for (mach_msg_type_number_t i = 0; i < curn; i++) mach_port_deallocate(mach_task_self(), cur[i]);
                vm_deallocate(mach_task_self(), (vm_address_t)cur, curn * sizeof(thread_act_t));
                break;
            }
        }
        for (mach_msg_type_number_t i = 0; i < curn; i++) mach_port_deallocate(mach_task_self(), cur[i]);
        vm_deallocate(mach_task_self(), (vm_address_t)cur, curn * sizeof(thread_act_t));
    }
    [log appendFormat:@"等待轮数=%u，注入%@\n", waited, injected ? @"成功 ✅" : @"未成功 ❌"];
    for (mach_msg_type_number_t i = 0; i < cnt; i++) mach_port_deallocate(mach_task_self(), list[i]);
    vm_deallocate(mach_task_self(), (vm_address_t)list, cnt * sizeof(thread_act_t));
    free(imgs);
    if (injected) { kr = KERN_SUCCESS; [log appendString:@"注入成功\n"]; }
    else { kr = KERN_FAILURE; [log appendString:@"❌ 所有线程都没跑起来\n"]; }
    *detail = log;
    return kr;
}

/// 注入 dylib 的统一入口：先试 frida 式（新线程，立刻能起），只有「代码页压根没执行过」才退回劫持法。
/// 之所以加这道闸：frida 路径失败但代码页执行过 ⇒ dlopen 本身也救不回来，退回劫持法只会白等几十秒。
kern_return_t remoteDlopen(task_t task, const char *path, NSString **detail) {
    NSMutableString *log = [NSMutableString string];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    if (n <= 0) { *detail = @"读不到远端镜像表（remoteImages 失败）"; if (imgs) free(imgs); return KERN_FAILURE; }
    const char *leaf = strrchr(path, '/');
    leaf = leaf ? leaf + 1 : path;
    for (int i = 0; i < n; i++)
        if (strstr(imgs[i].path, leaf)) {
            [log appendFormat:@"该 dylib 已在镜像表里（%@），无需注入\n", @(imgs[i].path)];
            *detail = log; free(imgs);
            return KERN_SUCCESS;
        }
    // ① frida 式：新线程 + R+X 代码页 + stub 里 pthread_create（不等用户态窗口）
    BOOL executed = NO;
    kern_return_t kr = remoteDlopenFrida(task, imgs, n, path, log, &executed);
    free(imgs);
    if (kr == KERN_SUCCESS) { *detail = log; return KERN_SUCCESS; }
    if (executed) {
        [log appendString:@"代码页已经执行过 ⇒ 问题在 stub/dlopen 本身，不再退回劫持法\n"];
        *detail = log;
        return KERN_FAILURE;
    }
    [log appendString:@"—— 退回劫持法（把已有线程的 PC 换成 dlopen、LR 停 pause）——\n"];
    NSString *d2 = nil;
    kern_return_t kr2 = remoteDlopenHijack(task, path, &d2);
    if (d2) [log appendFormat:@"%@\n", d2];
    *detail = log;
    return kr2;
}

/// !fd <pid|springboard|self> <dylib 路径>：只走 frida 式注入（新线程 + R+X 代码页），
/// 不退回劫持法。专给「牺牲进程」做验证用：万一代码页取指被判死，崩的只是靶子进程。
NSString *cmdFridaDlopen(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByString:@" "];
    if (parts.count < 2) return @"用法: !fd <pid|springboard|self> <dylib 绝对路径>\n";
    NSString *who = parts[0];
    pid_t pid = [who.lowercaseString hasPrefix:@"spring"] ? pidOfName("SpringBoard")
              : ([who.lowercaseString isEqualToString:@"self"] ? getpid() : (pid_t)atoi(who.UTF8String));
    if (pid <= 0) return @"用法: !fd <pid|springboard|self> <dylib 绝对路径>\n";
    NSString *path = [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)] componentsJoinedByString:@" "];
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"task_for_pid(%d) 失败: %s\n", pid, mach_error_string(kr)];
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    NSMutableString *log = [NSMutableString stringWithFormat:@"目标 pid=%d 路径=%@ 镜像数=%d\n", pid, path, n];
    BOOL executed = NO;
    kr = remoteDlopenFrida(task, imgs, n, path.UTF8String, log, &executed);
    if (imgs) free(imgs);
    mach_port_deallocate(mach_task_self(), task);
    [log appendFormat:@"结果：%@（代码页执行过=%d）\n", kr == KERN_SUCCESS ? @"成功 ✅" : @"失败 ❌", (int)executed];
    return log;
}

