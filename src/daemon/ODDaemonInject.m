#import "ODDaemonInternal.h"
#pragma mark - 注入器：task_for_pid + 远程 dlopen（安全模式下把 ODebug 塞回进程）

BOOL vmRead(task_t task, mach_vm_address_t addr, void *buf, size_t len) {
    mach_vm_size_t out = 0;
    kern_return_t kr = mach_vm_read_overwrite(task, addr, len,
                                             (mach_vm_address_t)(uintptr_t)buf, &out);
    return kr == KERN_SUCCESS && out == len;
}

/// 读远端镜像列表（task_dyld_info → dyld_all_image_infos → infoArray）。返回条数，失败 -1
int remoteImages(task_t task, odbg_image_t **out) {
    *out = NULL;
    applog(@"[dbg] remoteImages enter task=0x%x", task);
    task_dyld_info_data_t info;
    mach_msg_type_number_t cnt = TASK_DYLD_INFO_COUNT;
    if (task_info(task, TASK_DYLD_INFO, (task_info_t)&info, &cnt) != KERN_SUCCESS) return -1;
    mach_vm_address_t aii = info.all_image_info_addr;
    if (!aii) return -1;
    uint8_t hdr[16];
    if (!vmRead(task, aii, hdr, sizeof(hdr))) return -1;
    // struct dyld_all_image_infos: u32 version; u32 infoArrayCount; const dyld_image_info* infoArray;
    uint32_t count = *(uint32_t *)(hdr + 4);
    uint64_t arrayAddr = *(uint64_t *)(hdr + 8);
    if (!count || count > 4000 || !arrayAddr) return -1;
    size_t bytes = (size_t)count * 24;
    uint8_t *raw = malloc(bytes);
    if (!raw) return -1;
    if (!vmRead(task, arrayAddr, raw, bytes)) { free(raw); return -1; }
    odbg_image_t *imgs = calloc(count, sizeof(odbg_image_t));
    int n = 0;
    for (uint32_t i = 0; i < count; i++) {
        uint64_t load = *(uint64_t *)(raw + i * 24);
        uint64_t path = *(uint64_t *)(raw + i * 24 + 8);
        if (!load || !path) continue;
        imgs[n].loadAddr = load;
        imgs[n].pathAddr = path;
        char buf[512] = {0};
        if (vmRead(task, path, buf, sizeof(buf) - 1)) {
            memcpy(imgs[n].path, buf, sizeof(buf));
            n++;
        }
    }
    free(raw);
    *out = imgs;
    applog(@"[dbg] remoteImages leave n=%d", n);
    return n;
}

/// arm64e 上 dlsym/_dyld_get_image_header 返回的可能是带 PAC 签名的指针，算偏移前必须剥离
uint64_t stripPAC(uint64_t v) {
    // arm64e：dlsym 返回的函数指针带 PAC 签名（实测 0xe4110001c1d07168），高 16 位是签名，
    // 直接 & 低 48 位还原真实地址；__builtin_ptrauth_strip 在本机 SDK 上不生效（实测无效），不要用。
    // ★ iOS arm64e 用户态 VA 只有 47 位：bit47 及以上都是 PAC 签名位。
    // 之前用 48 位掩码会把 bit47 留下来，`sleep` 就解析成了 0x8001a3f201a8 这种垃圾地址（实测踩过）。
    return v & 0x00007FFFFFFFFFFFULL;
}

/// 在本地找出与远端同名镜像的符号偏移，再加到远端镜像基址上
uint64_t remoteSymbol(task_t task, odbg_image_t *imgs, int n,
                             const char *imageMatch, const char *sym) {
    void *localSym = dlsym(RTLD_DEFAULT, sym);
    if (!localSym) return 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *nm = _dyld_get_image_name(i);
        if (!nm || !strstr(nm, imageMatch)) continue;
        const void *hdr = _dyld_get_image_header(i);
        if (!hdr) continue;
        uint64_t symAddr = stripPAC((uint64_t)(uintptr_t)localSym);
        uint64_t imgBase = stripPAC((uint64_t)(uintptr_t)hdr);
        if (symAddr <= imgBase) continue;
        uint64_t off = symAddr - imgBase;
        if (off > 0x4000000ULL) continue;              // 偏移离谱 ⇒ 这个镜像不是持有该符号的那个
        for (int j = 0; j < n; j++) {
            if (!strstr(imgs[j].path, imageMatch)) continue;
            uint64_t cand = imgs[j].loadAddr + off;
            uint32_t w = 0;
            if (!vmRead(task, cand, &w, 4) || w == 0) continue;   // 远端该地址必须可读且非零
            return cand;
        }
    }
    return 0;
}

// 读取线程状态里的 PC「字段形态」：arm64e 是 __opaque_pc（签名形式），arm64 是 __pc
#if __has_feature(ptrauth_calls)
#define ODBG_PC_FIELD(ts) ((uint64_t)(uintptr_t)(ts).__opaque_pc)
#else
#define ODBG_PC_FIELD(ts) ((uint64_t)(uintptr_t)(ts).__pc)
#endif

void emitMov64(uint32_t *p, int *n, int rd, uint64_t val) {
    p[(*n)++] = 0xD2800000u | ((uint32_t)(val & 0xFFFF) << 5) | (uint32_t)rd;
    p[(*n)++] = 0xF2A00000u | ((uint32_t)((val >> 16) & 0xFFFF) << 5) | (uint32_t)rd;
    p[(*n)++] = 0xF2C00000u | ((uint32_t)((val >> 32) & 0xFFFF) << 5) | (uint32_t)rd;
    p[(*n)++] = 0xF2E00000u | ((uint32_t)((val >> 48) & 0xFFFF) << 5) | (uint32_t)rd;
}

/// 在目标进程里加载 dylib。
/// ★ 一路踩过来的三条硬约束（都是实测）：
///   1) 匿名内存取指会被内核判死 → 不能让目标执行我们自己写的 shellcode（用 thread_create_running 造线程必崩）；
///   2) 裸 mach 线程没有 pthread/TLS → 在它上面调 dlopen / pthread_create 也会当场崩（locationd 连崩数次）；
///   3) 目标里的 dlopen 是签名页里的正常代码 → 只要在**已有正规 pthread** 上执行就没问题。
/// 所以路线 = 劫持目标里已有的线程：把它的 PC 指到 dlopen（x0=路径、x1=3、LR=pause 停车），
/// 用线程自己的栈和 TLS；线程没被调度就原样还原，再换下一个线程试。
#if __has_feature(ptrauth_calls)
/// 把裸地址按 SDK 约定签成 PC 字段能接受的形式（process_independent_code + "pc"）
void *odbgSignPC(uint64_t raw) {
    void *pre = ptrauth_sign_unauthenticated((void *)(uintptr_t)raw, ptrauth_key_function_pointer, 0);
    arm_thread_state64_t t; memset(&t, 0, sizeof(t));
    __darwin_arm_thread_state64_set_pc_fptr(t, pre);
    return (void *)(uintptr_t)t.__opaque_pc;
}
/// 同上，但用 LR 的鉴别符 "lr"
void *odbgSignLR(uint64_t raw) {
    void *pre = ptrauth_sign_unauthenticated((void *)(uintptr_t)raw, ptrauth_key_function_pointer, 0);
    arm_thread_state64_t t; memset(&t, 0, sizeof(t));
    __darwin_arm_thread_state64_set_lr_fptr(t, pre);
    return (void *)(uintptr_t)t.__opaque_lr;
}
/// dlopen 用：先当作函数指针签一次，再走访问器转成内核要的 process_independent_code + "pc"
void *odbgPreSignedPC(uint64_t raw) {
    return ptrauth_sign_unauthenticated((void *)(uintptr_t)raw, ptrauth_key_function_pointer, 0);
}
void *odbgPreSignedLR(uint64_t raw) {
    return ptrauth_sign_unauthenticated((void *)(uintptr_t)raw, ptrauth_key_function_pointer, 0);
}
/// SP 用 process_independent_data + "sp"
void *odbgSignSP(uint64_t raw) {
    return ptrauth_sign_unauthenticated((void *)(uintptr_t)raw, ptrauth_key_process_independent_data,
                                        ptrauth_string_discriminator("sp"));
}
#endif

// ── 手写 arm64 stub 需要的一小把指令发射器（偏移 0，配合 add 用）────────────────
void emitInsn(uint32_t *p, int *n, uint32_t insn) { if (*n < 1000) p[(*n)++] = insn; }
void emitAddImm(uint32_t *p, int *n, int rd, int rn, uint32_t imm) {
    emitInsn(p, n, 0x91000000u | ((imm & 0xFFFu) << 10) | ((uint32_t)rn << 5) | (uint32_t)rd);
}
void __attribute__((unused)) emitLdr32(uint32_t *p, int *n, int rt, int rn) { emitInsn(p, n, 0xB9400000u | ((uint32_t)rn << 5) | (uint32_t)rt); }
void emitStr32(uint32_t *p, int *n, int rt, int rn) { emitInsn(p, n, 0xB9000000u | ((uint32_t)rn << 5) | (uint32_t)rt); }
void emitStr64(uint32_t *p, int *n, int rt, int rn) { emitInsn(p, n, 0xF9000000u | ((uint32_t)rn << 5) | (uint32_t)rt); }
void emitBlr(uint32_t *p, int *n, int rn) { emitInsn(p, n, 0xD63F0000u | ((uint32_t)rn << 5)); }
void emitRet(uint32_t *p, int *n) { emitInsn(p, n, 0xD65F03C0u); }
// PACIZA <Xd>：给函数指针签名。arm64e 的 _pthread_start 用认证分支调回调，不签就当场 auth-trap。
void emitPaciza(uint32_t *p, int *n, int rd) { emitInsn(p, n, 0xDAC123E0u | (uint32_t)rd); }
// b <label>：imm26 相对当前这条指令
void emitBLabel(uint32_t *p, int *n, int targetIdx) {
    emitInsn(p, n, 0x14000000u | ((uint32_t)(targetIdx - *n) & 0x03FFFFFFu));
}
// 回填 emitMov64 占位（占位时还不知道 routine 的地址）
void patchMov64(uint32_t *p, int idx, int rd, uint64_t val) {
    p[idx]     = 0xD2800000u | ((uint32_t)(val & 0xFFFF) << 5) | (uint32_t)rd;
    p[idx + 1] = 0xF2A00000u | ((uint32_t)((val >> 16) & 0xFFFF) << 5) | (uint32_t)rd;
    p[idx + 2] = 0xF2C00000u | ((uint32_t)((val >> 32) & 0xFFFF) << 5) | (uint32_t)rd;
    p[idx + 3] = 0xF2E00000u | ((uint32_t)((val >> 48) & 0xFFFF) << 5) | (uint32_t)rd;
}

// ─────────────────────────────────────────────────────────────────────────────
// frida 式注入：新线程 + 「写 R/W 再翻 R+X」的代码页 + stub 里 pthread_create
//
// 依据 frida 16.1.4（源码 /Users/tanyou/Desktop/1study_ios_tweak/000-frida/frida）：
//   frida-core/src/darwin/frida-helper-backend-glue.m:2277-2360  payload 分配 / 代码页翻 R+X / 数据页
//                                                :2390-2430  thread_create + set_state
//                                                :4816-4927  arm64 mach stub（paciza 回调 + mach_msg_receive 停车）
//                                                :4930-5010  arm64 pthread stub（dlopen/dlsym + 收尾）
// 相对我们旧的「劫持线程」法，四件事被改掉了：
//   1) 不等用户态窗口：thread_create 直接在目标里造一个新线程（空闲 SpringBoard 也能立刻起来）；
//   2) 匿名 RWX 页取指必崩 ⇒ 严格「mach_vm_allocate 可写 → 写 stub → mach_vm_protect(R|X)」；
//      （frida 的 gum/gummemory.c:207 在 Darwin arm64 上把 rwx 支持写死成 NONE，就是这条约束）
//   3) 裸 mach 线程没有 pthread/TLS ⇒ 它只允许调 mach 层 API（task_self_trap /
//      thread_self_trap / mach_port_allocate / pthread_create），真正的 dlopen 交给
//      pthread_create 出来的正规 pthread 干；
//   4) arm64e 的 _pthread_start 用认证分支调回调 ⇒ 传回调前必须 paciza（0xdac123e2）。
//
// 数据流：裸线程写 canary ⇒ 证明代码页真的执行了；pthread 写 dlopen 返回值与「收尾完成」标记；
//         daemon 轮询数据页 + 远端镜像表判定成功，失败时能区分「没跑到／pthread 没造出来／dlopen 失败」。
// ─────────────────────────────────────────────────────────────────────────────
#define ODBG_PAYLOAD_CODE_OFF   0x0
#define ODBG_PAYLOAD_DATA_OFF   0x4000
#define ODBG_PAYLOAD_STACK_OFF  0x8000
#define ODBG_PAYLOAD_STACK_SIZE 0x40000
#define ODBG_PAYLOAD_SIZE       (ODBG_PAYLOAD_STACK_OFF + ODBG_PAYLOAD_STACK_SIZE)

#define ODBG_D_TASK         0     // uint32  task_self_trap() 返回
#define ODBG_D_MACH_THREAD  4     // uint32  thread_self_trap() 返回（裸线程自己，收尾时终止它）
#define ODBG_D_RECV_PORT    8     // uint32  mach_port_allocate 的接收端口（裸线程在这上面等一个永不到来的消息）
#define ODBG_D_PTHREAD_RC   12    // uint32  pthread_create 返回值
#define ODBG_D_ENTRY_HIT    16    // uint64  canary：代码页第一件事就写它
#define ODBG_D_DLOPEN_RC    24    // uint64  dlopen 返回值（0 = 失败）
#define ODBG_D_ROUTINE_DONE 32    // uint64  收尾完成标记（0xC0FFEE）
#define ODBG_D_THREAD_SLOT  40    // uint64  pthread_create 输出的 pthread_t
#define ODBG_D_MSG          48    // mach_msg_empty_rcv_t（32 字节）
#define ODBG_D_MSGH_LOCAL_PORT (ODBG_D_MSG + 12)   // mach_msg_header_t 里 msgh_local_port 的偏移
#define ODBG_D_DLERR_PTR    88    // uint64 dlerror() 返回的错误字符串指针（dlopen 失败时用）
#define ODBG_D_PATH         96
#define ODBG_DATA_BYTES     (ODBG_D_PATH + 1024)

/// 返回 KERN_SUCCESS = 注入成功；*executed = 代码页是否真的跑起来过（决定要不要退回劫持法）

/// 远端符号地址的**字节校验**：远端前 n 字节必须和本进程同名符号一致。
/// 共享缓存里的代码在进程间逐字节相同，所以「偏移算错了」这种情况会被它挡住——
/// 真机教训：把 dlopen 的偏移照搬到 dlerror 上时地址错了，目标一调用 dlerror 就整进程被杀。
__attribute__((unused)) static BOOL odbgSymbolBytesMatch(task_t task, uint64_t cand, uint64_t localAddr, size_t n) {
    if (task == MACH_PORT_NULL || !cand || !localAddr || n == 0 || n > 64) return NO;
    uint8_t lb[64], rb[64];
    // 两边都用 vmRead 读，避免直接解引用（dlsym 返回的指针在 arm64e 上带签名/PAC 位，
    // 直接 memcpy 会 SIGSEGV —— 1.0.138 就是这么把 daemon 打成崩溃重启循环的）
    if (!vmRead(mach_task_self(), stripPAC(localAddr), lb, n)) return NO;
    if (!vmRead(task, cand, rb, n)) return NO;
    return memcmp(lb, rb, n) == 0;
}

/// 生成 frida 式注入 stub（返回指令条数）：
///   ① 裸 mach 线程段：写 canary → pthread_create_from_mach_thread(&slot, paciza(routine), arg)
///      → 记返回值 → 在 pause 里死循环停车（裸线程交给 pthread 收尾，自己不再返回）
///   ② pthread 回调段（routine）：dlopen(path, RTLD_NOW|RTLD_GLOBAL) → 记 rc/完成标记 → pthread_exit
/// 注意：所有地址都是**目标里**的绝对地址，必须等代码页/数据页分配完才能生成。
int odbgBuildFridaStub(uint32_t *code, uint64_t codeAddr, uint64_t dataAddr, uint32_t canary,
                              uint64_t pthreadCreAddr, uint64_t dlopenAddr, uint64_t pthreadExitAddr,
                              uint64_t dlerrorAddr, uint64_t pauseAddr,
                              uint64_t *routineAddrOut, uint64_t *parkAddrOut) {
    int cn = 0;
    // ① 裸 mach 线程的 stub：canary → pthread_create_from_mach_thread(&slot, paciza(routine), arg)
    //    → 记返回值 → 在 pause 里死循环停车（裸线程交给 pthread 收尾，自己不再返回）
    emitMov64(code, &cn, 19, dataAddr);
    emitMov64(code, &cn, 0, (uint64_t)canary);
    emitAddImm(code, &cn, 1, 19, ODBG_D_ENTRY_HIT); emitStr64(code, &cn, 0, 1);
    emitAddImm(code, &cn, 0, 19, ODBG_D_THREAD_SLOT);   // x0 = &slot（pthread_t 输出）
    emitMov64(code, &cn, 1, 0);                         // x1 = attr = NULL（★ frida 也是这么传的）
    int routineConstIdx = cn;
    emitMov64(code, &cn, 2, 0);                         // x2 = routine（占位，稍后回填）
    emitPaciza(code, &cn, 2);                           // ★ arm64e：回调指针必须签名（C 函数指针 = paciza）
    emitMov64(code, &cn, 3, dataAddr);                  // x3 = arg（回调参数，本回调用不到）
    emitMov64(code, &cn, 16, pthreadCreAddr); emitBlr(code, &cn, 16);
    emitAddImm(code, &cn, 1, 19, ODBG_D_PTHREAD_RC); emitStr32(code, &cn, 0, 1);
    int parkIdx = cn;                                   // 停车：while (1) pause();
    emitMov64(code, &cn, 16, pauseAddr); emitBlr(code, &cn, 16);
    emitBLabel(code, &cn, parkIdx);
    // ② 正规 pthread 上的 stub：dlopen(path, RTLD_NOW|RTLD_GLOBAL) → 记 rc / 完成标记 → pthread_exit
    int routineIdx = cn;
    emitMov64(code, &cn, 19, dataAddr);
    emitAddImm(code, &cn, 0, 19, ODBG_D_PATH);
    emitMov64(code, &cn, 1, 3);
    emitMov64(code, &cn, 16, dlopenAddr); emitBlr(code, &cn, 16);
    emitAddImm(code, &cn, 1, 19, ODBG_D_DLOPEN_RC); emitStr64(code, &cn, 0, 1);
    if (dlerrorAddr) {                                  // 成功时 dlerror() 返回 NULL，顺手记下 dyld 的报错文本
        emitAddImm(code, &cn, 1, 19, ODBG_D_DLERR_PTR);
        emitMov64(code, &cn, 16, dlerrorAddr); emitBlr(code, &cn, 16);
        emitStr64(code, &cn, 0, 1);
    }
    emitMov64(code, &cn, 0, 0xC0FFEEULL);
    emitAddImm(code, &cn, 1, 19, ODBG_D_ROUTINE_DONE); emitStr64(code, &cn, 0, 1);
    if (pthreadExitAddr) { emitMov64(code, &cn, 16, pthreadExitAddr); emitBlr(code, &cn, 16); }
    emitRet(code, &cn);
    uint64_t routineAddr = codeAddr + (uint64_t)routineIdx * 4;
    uint64_t parkAddr    = codeAddr + (uint64_t)parkIdx * 4;
    patchMov64(code, routineConstIdx, 2, routineAddr);
    *routineAddrOut = routineAddr;
    *parkAddrOut = parkAddr;
    return cn;
}

kern_return_t remoteDlopenFrida(task_t task, odbg_image_t *imgs, int n, const char *path,
                                      NSMutableString *log, BOOL *executed) {
    *executed = NO;
    uint64_t dlopenAddr    = remoteSymbol(task, imgs, n, "libdyld.dylib", "dlopen");
    // ★ 关键教训（真机实测）：裸 mach 线程上直接调 pthread_create 会把靶子进程搞死。
    //   frida 的解法是优先用 Apple 私有 SPI pthread_create_from_mach_thread（它能从裸线程安全建 pthread）。
    uint64_t pthreadCreAddr  = remoteSymbol(task, imgs, n, "libsystem_pthread.dylib", "pthread_create_from_mach_thread");
    uint64_t pthreadExitAddr = remoteSymbol(task, imgs, n, "libsystem_pthread.dylib", "pthread_exit");
    // ★ 真机教训（1.0.137/1.0.139 两次）：在目标我们新建的 pthread 上调用 dlerror() 会把**整个进程**打死
    //   （收尾标记写不出、canary 已写、目标 5 秒内换 pid）。地址校验是通过的，所以问题不是偏移，而是
    //   dlerror 依赖 dyld 自己的每线程错误状态——我们这条线程不是 dyld 初始化出来的。
    //   ⇒ 注入流程彻底不碰 dlerror（失败时只看 dlopen 返回值 + 镜像表）。
    uint64_t dlerrorAddr     = 0;
    uint64_t pauseAddr       = remoteSymbol(task, imgs, n, "libsystem_c.dylib", "pause");
    const uint32_t canary = 0x0DB60001u;
    if (!dlopenAddr || !pthreadCreAddr || !pauseAddr) {
        [log appendFormat:@"[frida] 远端符号不全（dlopen=0x%llx pthread_create_from_mach_thread=0x%llx pause=0x%llx）⇒ 退回劫持法\n",
                          dlopenAddr, pthreadCreAddr, pauseAddr];
        return KERN_FAILURE;
    }
    // ★ 布局教训（真机实测）：代码页/数据页/栈 **必须各自单独分配**。
    //   一整块大分配（code+0x0 / data+0x4000 / stack+0x8000 同处一块）在真机上必死：
    //   把大块里的第一页单独翻成 R|X 之后，目标线程一取指就整进程被杀（同尺寸的独立页则完全正常）。
    mach_vm_address_t codePage = 0, dataPage = 0;
    kern_return_t kr = mach_vm_allocate(task, &codePage, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[frida] 代码页分配失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    kr = mach_vm_allocate(task, &dataPage, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[frida] 数据页分配失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    uint64_t codeAddr = (uint64_t)codePage;
    uint64_t dataAddr = (uint64_t)dataPage;
    uint64_t stackTop = 0;

    uint32_t code[1024];
    uint64_t routineAddr = 0, parkAddr = 0;
    int cn = odbgBuildFridaStub(code, codeAddr, dataAddr, canary, pthreadCreAddr, dlopenAddr,
                                pthreadExitAddr, dlerrorAddr, pauseAddr, &routineAddr, &parkAddr);

    // 数据页：路径字符串 + 各槽位清零（canary 槽、pthread_t 槽、返回值槽都由 stub 回写）
    uint8_t data[ODBG_DATA_BYTES];
    memset(data, 0, sizeof(data));
    uint32_t msgSize = 32;                                  // 遗留字段：别的路径用，保留无害
    memcpy(data + ODBG_D_MSG + 4, &msgSize, 4);
    size_t pathLen = strlen(path) + 1;
    if (pathLen > 1000) pathLen = 1000;
    memcpy(data + ODBG_D_PATH, path, pathLen);
    mach_vm_write(task, dataAddr, (vm_offset_t)data, (mach_msg_type_number_t)sizeof(data));
    mach_vm_write(task, codeAddr, (vm_offset_t)code, (mach_msg_type_number_t)(cn * 4));
    // ★ 写 R/W → 翻成 R+X（绝不能是 RWX）；真机 `!rx` 已证实目标里这种页可以取指
    kr = mach_vm_protect(task, codeAddr, 0x4000, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[frida] 代码页翻 R|X 失败：%s ⇒ 退回劫持法（什么都没执行过，目标没被碰过）\n",
                          mach_error_string(kr)];
        return KERN_FAILURE;
    }
    [log appendFormat:@"[frida] code@0x%llx data@0x%llx（stub %d 字节，已翻 R|X；"
                      @"pthread_create_from_mach_thread@0x%llx）\n",
                      codeAddr, dataAddr, cn * 4, pthreadCreAddr];

    thread_act_t th = MACH_PORT_NULL;
    NSString *err = nil;
    kr = remoteNewThread2(task, codeAddr, parkAddr, 0, dataAddr, 0, 0, &stackTop, &th, &err);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[frida] 建线程失败：%s %@ ⇒ 退回劫持法\n", mach_error_string(kr), err ?: @""];
        return kr;
    }
    [log appendFormat:@"[frida] 裸线程已起（PC=代码页入口 0x%llx / SP=0x%llx / LR=停车点 0x%llx）\n",
                      codeAddr, stackTop, parkAddr];

    const char *leaf = strrchr(path, '/');
    leaf = leaf ? leaf + 1 : path;
    BOOL injected = NO;
    uint64_t canarySeen = 0, dlopenRc = 0, done = 0, slot = 0;
    uint32_t pthreadRc = 0;
    for (int k = 0; k < 100 && !injected; k++) {           // 最多 ~10 秒
        usleep(k < 6 ? 5000 : 100 * 1000);                 // ★ 头几轮 5ms 密集采样：要抓「还没跑就死」的瞬间
        BOOL canaryOk = vmRead(task, dataAddr + ODBG_D_ENTRY_HIT, &canarySeen, 8);
        vmRead(task, dataAddr + ODBG_D_PTHREAD_RC, &pthreadRc, 4);
        vmRead(task, dataAddr + ODBG_D_DLOPEN_RC, &dlopenRc, 8);
        vmRead(task, dataAddr + ODBG_D_ROUTINE_DONE, &done, 8);
        vmRead(task, dataAddr + ODBG_D_THREAD_SLOT, &slot, 8);
        if (k < 6) {
            arm_thread_state64_t cst; memset(&cst, 0, sizeof(cst));
            mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
            kern_return_t gk = thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&cst, &sc);
            [log appendFormat:@"[frida] #%d canary=%@(0x%llx) 数据页%@ 线程=%@\n", k,
                              canarySeen == (uint64_t)canary ? @"✓" : @"✗", canarySeen,
                              canaryOk ? @"可读" : @"读不到",
                              gk == KERN_SUCCESS ? [NSString stringWithFormat:@"活着 PC=0x%llx", odbgStatePC(&cst)]
                                                 : [NSString stringWithFormat:@"死(%s)", mach_error_string(gk)]];
        }
        odbg_image_t *i2 = NULL;
        int n2 = remoteImages(task, &i2);
        for (int j = 0; j < n2; j++) if (strstr(i2[j].path, leaf)) { injected = YES; break; }
        if (i2) free(i2);
        if (!injected && done == 0xC0FFEEULL) break;       // 回调已收尾但镜像没出现 ⇒ dlopen 失败
    }
    if (canarySeen == (uint64_t)canary) *executed = YES;
    [log appendFormat:@"[frida] canary=%s pthread_create_from_mach_thread=返回 %u pthread_t=0x%llx dlopen=0x%llx 收尾=%@\n",
                      *executed ? "✓ 代码页已执行" : "✗ 没出现",
                      pthreadRc, slot, dlopenRc, done == 0xC0FFEEULL ? @"✓ 已完成" : @"✗ 未完成"];
    if (!*executed)
        [log appendString:@"[frida] ⚠️ 新线程压根没跑到代码页 ⇒ 与 dlopen 无关（看代码页/R+X 或 set_state）\n"];
    else if (pthreadRc != 0)
        [log appendFormat:@"[frida] ⚠️ pthread_create_from_mach_thread 返回 %u ⇒ 没造出 pthread\n", pthreadRc];
    else if (!injected && done == 0xC0FFEEULL && dlopenRc == 0) {
        [log appendString:@"[frida] dlopen 返回 0（失败）：路径不对 / 签名不被接受 / 依赖不可加载\n"];
        uint64_t errPtr = 0;
        if (vmRead(task, dataAddr + ODBG_D_DLERR_PTR, &errPtr, 8) && errPtr) {
            char ebuf[512]; memset(ebuf, 0, sizeof(ebuf));
            if (vmRead(task, errPtr, ebuf, sizeof(ebuf) - 1))
                [log appendFormat:@"[frida] dyld 原话：%s\n", ebuf];
        } else {
            [log appendString:@"[frida] （dyld 没给出错误文本）\n"];
        }
    }
    // ★ 绝不能 thread_terminate 目标里的线程：真机实测会让本 daemon 被内核当场杀掉（EXC_GUARD）
    mach_port_deallocate(mach_task_self(), th);
    if (injected) {
        [log appendString:@"[frida] 注入成功（pthread_create_from_mach_thread 法，无需等用户态窗口）✅\n"];
        return KERN_SUCCESS;
    }
    return KERN_FAILURE;
}

/// ★★ 「直接调目标自己的 dlopen」法（真机实测：匿名 R+X 代码页取指必被杀，此法不用代码页）：
///   thread_create 出裸线程后，x0..x7 完全由我们掌控 ⇒ 直接把 PC 设成目标镜像里**已签名、已在跑**的
///   dlopen（libdyld.dylib），x0 = 我们写进目标数据页的路径字符串，x1 = RTLD 标志，LR = 目标的 pause
///   （dlopen 返回后停在那儿，不会落回 0）。整条链只调「目标已有的代码」，没有任何自造可执行页。
///   与 frida 的区别：frida 会先造正规 pthread 再 dlopen（怕裸线程没有 TLS）；这里先直接试，
///   成了就省掉整个 stub/pthread 阶段。风险：dlopen 或被加载库的初始化若碰线程 TLS，线程会崩
///   （整个靶子进程一起死）⇒ 先在 !spawn 出来的牺牲进程上验证，别拿 SpringBoard 试。
kern_return_t remoteDlopenDirect(task_t task, odbg_image_t *imgs, int n, const char *path,
                                       NSMutableString *log, BOOL *executed) {
    *executed = NO;
    uint64_t dlopenAddr = remoteSymbol(task, imgs, n, "libdyld.dylib", "dlopen");
    uint64_t pauseAddr  = remoteSymbol(task, imgs, n, "libsystem_c.dylib", "pause");
    if (!dlopenAddr || !pauseAddr) {
        [log appendFormat:@"[direct] 远端符号缺失：dlopen=0x%llx pause=0x%llx\n", dlopenAddr, pauseAddr];
        return KERN_FAILURE;
    }
    mach_vm_address_t dataAddr = 0;
    kern_return_t kr = mach_vm_allocate(task, &dataAddr, 0x4000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[direct] 路径页分配失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    size_t plen = strlen(path) + 1;
    if (plen > 4000) plen = 4000;
    kr = mach_vm_write(task, dataAddr, (vm_offset_t)path, (mach_msg_type_number_t)plen);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[direct] 写路径失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    mach_vm_address_t stack = 0;
    kr = mach_vm_allocate(task, &stack, 0x40000, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[direct] 栈分配失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    uint64_t stackTop = ((uint64_t)stack + 0x40000 - 16) & ~0xFULL;

    thread_act_t th = MACH_PORT_NULL;
    kr = thread_create(task, &th);
    if (kr != KERN_SUCCESS) {
        [log appendFormat:@"[direct] thread_create 失败：%s\n", mach_error_string(kr)];
        return kr;
    }
    arm_thread_state64_t ts; memset(&ts, 0, sizeof(ts));
#if __has_feature(ptrauth_calls)
    __darwin_arm_thread_state64_set_pc_fptr(ts, odbgPreSignedPC(dlopenAddr));
    __darwin_arm_thread_state64_set_lr_fptr(ts, odbgPreSignedLR(pauseAddr));
    __darwin_arm_thread_state64_set_sp(ts, (void *)(uintptr_t)stackTop);
#else
    ts.__pc = dlopenAddr; ts.__lr = pauseAddr; ts.__sp = stackTop;
#endif
    ts.__x[0] = (uint64_t)dataAddr;      // dlopen 的第 1 参：路径
    ts.__x[1] = 3;                       // dlopen 的第 2 参：RTLD_LAZY|RTLD_NOW
    kern_return_t sk = thread_set_state(th, ARM_THREAD_STATE64, (thread_state_t)&ts, ARM_THREAD_STATE64_COUNT);
    if (sk != KERN_SUCCESS) {
        [log appendFormat:@"[direct] thread_set_state 失败：%s\n", mach_error_string(sk)];
        thread_terminate(th);
        mach_port_deallocate(mach_task_self(), th);
        return KERN_FAILURE;
    }
    thread_resume(th);
    [log appendFormat:@"[direct] PC=dlopen@0x%llx x0=0x%llx(\"%s\") x1=3 LR=pause@0x%llx SP=0x%llx\n",
                      dlopenAddr, (uint64_t)dataAddr, path, pauseAddr, stackTop];

    const char *leaf = strrchr(path, '/');
    leaf = leaf ? leaf + 1 : path;
    BOOL injected = NO;
    for (int k = 0; k < 120 && !injected; k++) {
        usleep(100 * 1000);
        odbg_image_t *i2 = NULL;
        int n2 = remoteImages(task, &i2);
        for (int j = 0; j < n2; j++) if (strstr(i2[j].path, leaf)) { injected = YES; break; }
        if (i2) free(i2);
        if (!injected && (k == 20 || k == 60)) {       // 诊断：2 秒 / 6 秒时看一眼线程 PC（LR 在 pause 里=已返回）
            arm_thread_state64_t cur; memset(&cur, 0, sizeof(cur));
            mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
            kern_return_t gk = thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&cur, &sc);
            if (gk == KERN_SUCCESS) {
                uint64_t pc = odbgStatePC(&cur);
                BOOL parked = odbgParkedInPause(&cur, pauseAddr);
                [log appendFormat:@"[direct] %d ms 后线程 PC=0x%llx LR=0x%llx（dlopen=0x%llx pause=0x%llx %@）\n",
                                  (k + 1) * 100, pc,
                                  (uint64_t)(uintptr_t)__darwin_arm_thread_state64_get_lr(cur),
                                  dlopenAddr, pauseAddr,
                                  (parked ? @"LR 在 pause 里 ⇒ dlopen 已返回" : @"还没返回 ⇒ dlopen 里/线程已死")];
            } else {
                [log appendFormat:@"[direct] %d ms 后 thread_get_state=%s ⇒ 线程已死（多半 TLS/异常）\n",
                                  (k + 1) * 100, mach_error_string(gk)];
                break;
            }
        }
    }
    if (injected) {
        *executed = YES;
        [log appendString:@"[direct] 注入成功（新线程直接调目标自己的 dlopen）✅\n"];
    } else {
        [log appendString:@"[direct] ❌ 镜像表里没出现该 dylib\n"];
    }
    // 不能对 target 里的新线程调 thread_terminate：实测 daemon 会被内核直接杀掉（见 !call 注释）
    mach_port_deallocate(mach_task_self(), th);
    return injected ? KERN_SUCCESS : KERN_FAILURE;
}
