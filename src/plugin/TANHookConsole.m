/**
 * TANHookConsole - ODebug 动态方法观察（log-only hook）实现
 *
 * 安全约束（v2，崩溃根因修复）：
 *  - hook body 只做纯 C 操作：class_getName + 指针 %p + POSIX write 写文件。
 *    绝不调用对象方法（description/isKindOfClass/KVC）——scene 激活敏感时机对象
 *    可能正在释放，objc_msgSend 到悬垂指针 = SIGSEGV（@try 挡不住）= SpringBoard 崩溃。
 *  - 日志文件 /var/jb/tmp/ODebugHook.log（多路径 fallback）。
 *  - hook 列表持久化到 CFPreferences（com.tanyou.odebug/hookList），ODebug 每次注入
 *    （含 SpringBoard 重启后）自动恢复挂载，长按取证不因重启丢失。
 *  - !unhook 用 hook 前 method_getImplementation 保存的原 IMP 恢复。
 */
#import "TANHookConsole.h"
#import "TANReconIndex.h"
#import "TANReverseEvidence.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <mach/mach.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <fcntl.h>
#import <pthread.h>
#import <unistd.h>

// substrate hook（ODebug 已链接 libsubstrate）
extern void MSHookMessageEx(Class _class, SEL message, IMP imp, IMP *result);

// 本地响应发送（TANDebugConsole.m 的 tan_sendRsp 是 static，跨文件不可见，这里自实现）
static void tan_sendRsp(int fd, NSString *msg) {
    if (!msg) return;
    @try {
        TANREAppendOutput(msg);
        msg = [msg stringByAppendingString:@"\n__ODEBUG_END__\n"];
        const char *s = [msg UTF8String];
        size_t len = strlen(s), off = 0;
        while (off < len) {
            ssize_t w = write(fd, s + off, len - off);
            if (w <= 0) break;
            off += (size_t)w;
        }
    } @catch (NSException *e) {}
}

#pragma mark - 注册表（纯 C 槽位数组：hook 触发路径零 ObjC 零锁）

// 每个槽：类名 + selector + orig trampoline + 原 IMP（unhook 用）+ 规范签名
#define TAN_HOOK_MAX_SLOTS 32
typedef struct {
    Class cls;          // meta class 也可（类方法）
    SEL sel;
    IMP origTramp;      // MSHookMessageEx 返回的 orig（hook body 调用）
    IMP rawImp;         // hook 前 method_getImplementation（unhook 恢复）
    time_t expiresAt;   // 0 = 不过期；跨进程重启仍沿用绝对时间
    char sig[64];       // 规范签名（v@:B 形式）
    int inUse;
    int retiredVII;     // v@:@@ 入口一旦使用，进程内永久保留上下文；最多 32 次
} TANHookSlot;

static TANHookSlot tan_hookSlots[TAN_HOOK_MAX_SLOTS];
static pthread_mutex_t tan_hookMutex = PTHREAD_MUTEX_INITIALIZER; // 仅控制台线程写用
static volatile uint64_t tan_hookSequence = 0;
static off_t tan_hookLogSessionOffset = 0;

// 首个新 hook 安装前记录日志末尾。trace log 只返回本次 hook 会话追加的内容，
// 避免历史 TOJB/menu 日志被误当成本轮输出。
static void tan_hookMarkLogSessionStart(void) {
    const char *paths[] = {
        "/var/jb/tmp/ODebugHook.log",
        "/tmp/ODebugHook.log",
        "/var/jb/var/mobile/Documents/ODebugHook.log",
        "/var/mobile/Documents/ODebugHook.log",
    };
    tan_hookLogSessionOffset = 0;
    for (int i = 0; i < 4; i++) {
        struct stat st;
        if (stat(paths[i], &st) == 0 && S_ISREG(st.st_mode)) {
            tan_hookLogSessionOffset = st.st_size;
            return;
        }
    }
}

// hook body 专用：只读遍历槽位找 orig（无锁——槽位写完后不再修改 origTramp；
// 但 unhook 会清 inUse，可能读到已清槽。妥协：hook body 里读到 inUse==0 就当没 hook 直接调系统原 IMP？
// 更安全：unhook 后槽位保留 origTramp 但 inUse=0，hook body 找不到就调用原始系统方法（通过 objc_msgSend 直调 self/sel）。
// 实际场景 unhook 极少且与触发同线程竞争极低，这里用原子读 inUse 保护。）
static IMP tan_hookOrigFor(Class cls, SEL sel) {
    // 接收者常是挂载类的子类（如 TOJBFloatingNativeSceneReceiver 继承
    // TOJBFloatingNativeWindowView），hook body 里 object_getClass 得到的是子类。
    // 只比精确类会找不到槽位，模板回退成 0 并跳过原方法，等于篡改业务结果。
    // 因此沿继承链就近查找：子类自己也被 hook 时优先命中子类槽位。
    for (Class c = cls; c != Nil; c = class_getSuperclass(c)) {
        for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
            TANHookSlot *s = &tan_hookSlots[i];
            if (s->cls == c && s->sel == sel) {
                __sync_synchronize();
                // unhook 先恢复 method，再清 inUse。已经进入旧 hook body 的调用仍能
                // 找到 origTramp；极端竞态下至少回退到 rawImp，不能跳过原方法。
                return s->inUse ? s->origTramp : s->rawImp;
            }
        }
    }
    return NULL;
}

static int tan_hookSlotIndex(Class cls, SEL sel) {
    for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
        TANHookSlot *s = &tan_hookSlots[i];
        if (s->inUse && s->cls == cls && s->sel == sel) return i;
    }
    return -1;
}

// 找空闲槽（调用方需持有 tan_hookMutex）
static int tan_hookFreeSlot(void) {
    for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
        if (!tan_hookSlots[i].inUse && !tan_hookSlots[i].retiredVII) return i;
    }
    return -1;
}

static int tan_hookActiveCount(void) {
    int count = 0;
    pthread_mutex_lock(&tan_hookMutex);
    for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
        if (tan_hookSlots[i].inUse) count++;
    }
    pthread_mutex_unlock(&tan_hookMutex);
    return count;
}

#pragma mark - 日志写入（纯 C，零对象调用）

static void tan_hookWriteRaw(const char *line) {
    if (!line) return;
    size_t len = strlen(line);
    const char *paths[] = {
        "/var/jb/tmp/ODebugHook.log",
        "/tmp/ODebugHook.log",
        "/var/jb/var/mobile/Documents/ODebugHook.log",
        "/var/mobile/Documents/ODebugHook.log",
    };
    for (int i = 0; i < 4; i++) {
        int fd = open(paths[i], O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd < 0) continue;
        ssize_t off = 0;
        while (off < (ssize_t)len) {
            ssize_t w = write(fd, line + off, len - (size_t)off);
            if (w <= 0) break;
            off += w;
        }
        close(fd);
    }
}

// hook body 专用：拼一行 [时间] -[类 selector] 参数=%p 返回=%p 后写文件。
// 纯 C：class_getName(读取类名) + 指针值，不调用任何对象方法。
// arm64：读取浮点寄存器 d0-d7（hook body 进入时，double 参数所在位置）
static void tan_captureDoubles(double out[8]) {
    __asm__ volatile(
        "stp d0, d1, [%0]\n"
        "stp d2, d3, [%0, #16]\n"
        "stp d4, d5, [%0, #32]\n"
        "stp d6, d7, [%0, #48]\n"
        : : "r"(out) : "memory");
}

static BOOL tan_hookPointerReadable(const void *pointer) {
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

static const char *tan_hookObjectClassName(const void *pointer) {
    if (!pointer || !tan_hookPointerReadable(pointer)) return "?";
    id object = (__bridge id)pointer;
    Class cls = object_getClass(object);
    return cls ? class_getName(cls) : "?";
}

static TANHookSlot *tan_hookActiveSlot(Class cls, SEL sel) {
    for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
        TANHookSlot *slot = &tan_hookSlots[i];
        if (slot->inUse && slot->cls == cls && slot->sel == sel) return slot;
    }
    return NULL;
}

static void tan_hookEmit(const void *receiver, Class cls, SEL sel, int argc, const void *args[], const double *dvals, int dcount, const void *ret) {
    char buf[1024];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    uint64_t sequence = __sync_add_and_fetch(&tan_hookSequence, 1);
    size_t used = 0;
    const char *kind = class_isMetaClass(cls) ? "+" : "-";
    int n = snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] seq=%llu thread=%p %s[%s %s] main=%d receiver=%p",
                     (long long)tv.tv_sec, (int)tv.tv_usec,
                     (unsigned long long)sequence, (void *)pthread_self(),
                     kind, class_getName(cls), sel_getName(sel), pthread_main_np() != 0, receiver);
    if (n > 0) used = (size_t)n;
    for (int i = 0; i < argc && used < sizeof(buf) - 32; i++) {
        n = snprintf(buf + used, sizeof(buf) - used, " arg%d=%p", i, args[i]);
        if (n > 0) used += (size_t)n;
    }
    for (int i = 0; i < dcount && used < sizeof(buf) - 40; i++) {
        n = snprintf(buf + used, sizeof(buf) - used, " d%d=%.4f", i, dvals[i]);
        if (n > 0) used += (size_t)n;
    }
    TANHookSlot *slot = tan_hookActiveSlot(cls, sel);
    if (slot && strlen(slot->sig) > 2) {
        const char *signature = slot->sig + 2;
        for (int i = 0; i < argc && i < 8 && used < sizeof(buf) - 80; i++) {
            char type = signature[i];
            if (!type) break;
            if (type == '@') {
                n = snprintf(buf + used, sizeof(buf) - used,
                    " arg%dClass=%s", i, tan_hookObjectClassName(args[i]));
            } else if (type == 'B') {
                n = snprintf(buf + used, sizeof(buf) - used,
                    " arg%dBOOL=%d", i, args[i] ? 1 : 0);
            } else if (strchr("cCsSiIlLqQ", type)) {
                n = snprintf(buf + used, sizeof(buf) - used,
                    " arg%dInt=%lld", i, (long long)(intptr_t)args[i]);
            } else {
                n = 0;
            }
            if (n > 0) used += (size_t)n;
        }
    }
    if (used < sizeof(buf) - 32) {
        n = snprintf(buf + used, sizeof(buf) - used, " => %p", ret);
        if (n > 0) used += (size_t)n;
        if (slot && slot->sig[0] == '@' && ret && used < sizeof(buf) - 80) {
            n = snprintf(buf + used, sizeof(buf) - used,
                " retClass=%s", tan_hookObjectClassName(ret));
            if (n > 0) used += (size_t)n;
        } else if (slot && slot->sig[0] == 'B' && used < sizeof(buf) - 80) {
            n = snprintf(buf + used, sizeof(buf) - used,
                " retBOOL=%d", ret ? 1 : 0);
            if (n > 0) used += (size_t)n;
        }
        if (used < sizeof(buf) - 2) buf[used++] = '\n';
        buf[used] = '\0';
    } else {
        buf[sizeof(buf) - 2] = '\n';
        buf[sizeof(buf) - 1] = '\0';
    }
    tan_hookWriteRaw(buf);
}

// 只记录正常返回，不把“进入方法”当成“写入完成”。receiver是进入前取得的
// 原始指针；原方法可能已移除/释放对象，此处不解引用、不保活，也不再次检查参数。
// 单独tag保留旧TANHook调用计数语义；当前只用于v@:与v@:@两种void入口。
static void tan_hookEmitVoidReturn(Class cls, SEL sel, const void *receiver) {
    char buf[512];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    uint64_t sequence = __sync_add_and_fetch(&tan_hookSequence, 1);
    int length = snprintf(buf, sizeof(buf),
        "%lld.%06d [TANHookReturn] seq=%llu thread=%p %s[%s %s] main=%d receiver=%p\n",
        (long long)tv.tv_sec, (int)tv.tv_usec, (unsigned long long)sequence,
        (void *)pthread_self(), class_isMetaClass(cls) ? "+" : "-",
        class_getName(cls), sel_getName(sel), pthread_main_np() != 0, receiver);
    if (length < 0) return;
    if ((size_t)length >= sizeof(buf)) {
        buf[sizeof(buf)-2]='\n';buf[sizeof(buf)-1]='\0';
    }
    tan_hookWriteRaw(buf);
}

// 非 hook 路径的日志（HOOKED/UNHOOKED/自动恢复记录）：纯 C 前缀
static void tan_hookLogC(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    tan_hookWriteRaw(buf);
}

#pragma mark - 签名模板（按 type encoding，hook body 全纯 C）

// v@:   (void)(id, SEL)
static void tan_hook_v(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    const void *receiver = (__bridge const void *)self;
    void (*orig)(id, SEL) = (void (*)(id, SEL))tan_hookOrigFor(cls, _cmd);
    double td[8]; tan_captureDoubles(td); tan_hookEmit((__bridge const void *)self, cls, _cmd, 0, NULL, td, 8, NULL);
    // 普通trace只记录元数据，不因类名碰巧相同而调用额外getter。
    // 几何/对象状态改用已核镜像和ABI、且在主线程执行的windowstate profile。
    if (orig) {
        orig(self, _cmd);
        tan_hookEmitVoidReturn(cls, _cmd, receiver);
    }
}

// v@:B  (void)(id, SEL, BOOL)
static void tan_hook_vB(id self, SEL _cmd, BOOL b) {
    Class cls = object_getClass(self);
    void (*orig)(id, SEL, BOOL) =
        (void (*)(id, SEL, BOOL))tan_hookOrigFor(cls, _cmd);
    const void *args[1] = { (const void *)(uintptr_t)(b ? 1 : 0) };
    double td[8]; tan_captureDoubles(td); tan_hookEmit((__bridge const void *)self, cls, _cmd, 1, args, td, 8, NULL);
    if (orig) orig(self, _cmd, b);
}

// v@:@  (void)(id, SEL, id)
static void tan_hook_vI(id self, SEL _cmd, id p) {
    Class cls = object_getClass(self);
    const void *receiver = (__bridge const void *)self;
    void (*orig)(id, SEL, id) =
        (void (*)(id, SEL, id))tan_hookOrigFor(cls, _cmd);
    const void *args[1] = { (__bridge const void *)p };
    double td[8]; tan_captureDoubles(td); tan_hookEmit((__bridge const void *)self, cls, _cmd, 1, args, td, 8, NULL);
    if (orig) {
        orig(self, _cmd, p);
        tan_hookEmitVoidReturn(cls, _cmd, receiver);
    }
}

// v@:@@：固定安装槽入口，不从实际 receiver class 反推原 IMP。
// retired 槽永不复用；移除期间已进入入口的调用仍持原 owner/SEL/trampoline。
static void tan_hook_vIIForSlot(unsigned index, id self, SEL _cmd, id p1, id p2) {
    TANHookSlot *slot = &tan_hookSlots[index];
    void (*orig)(id, SEL, id, id) =
        (void (*)(id, SEL, id, id))__atomic_load_n(&slot->origTramp, __ATOMIC_ACQUIRE);
    const void *args[2] = { (__bridge const void *)p1, (__bridge const void *)p2 };
    double td[8]; tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, slot->cls, slot->sel, 2, args, td, 8, NULL);
    if (orig) orig(self, _cmd, p1, p2);
}
#define TAN_VII_SLOT(N) static void tan_hook_vII_##N(id self, SEL cmd, id a, id b) { tan_hook_vIIForSlot(N,self,cmd,a,b); }
TAN_VII_SLOT(0)
TAN_VII_SLOT(1)
TAN_VII_SLOT(2)
TAN_VII_SLOT(3)
TAN_VII_SLOT(4)
TAN_VII_SLOT(5)
TAN_VII_SLOT(6)
TAN_VII_SLOT(7)
TAN_VII_SLOT(8)
TAN_VII_SLOT(9)
TAN_VII_SLOT(10)
TAN_VII_SLOT(11)
TAN_VII_SLOT(12)
TAN_VII_SLOT(13)
TAN_VII_SLOT(14)
TAN_VII_SLOT(15)
TAN_VII_SLOT(16)
TAN_VII_SLOT(17)
TAN_VII_SLOT(18)
TAN_VII_SLOT(19)
TAN_VII_SLOT(20)
TAN_VII_SLOT(21)
TAN_VII_SLOT(22)
TAN_VII_SLOT(23)
TAN_VII_SLOT(24)
TAN_VII_SLOT(25)
TAN_VII_SLOT(26)
TAN_VII_SLOT(27)
TAN_VII_SLOT(28)
TAN_VII_SLOT(29)
TAN_VII_SLOT(30)
TAN_VII_SLOT(31)
#undef TAN_VII_SLOT
static IMP tan_hook_vIIForIndex(int index) {
    static IMP const entries[TAN_HOOK_MAX_SLOTS] = { (IMP)tan_hook_vII_0, (IMP)tan_hook_vII_1, (IMP)tan_hook_vII_2, (IMP)tan_hook_vII_3, (IMP)tan_hook_vII_4, (IMP)tan_hook_vII_5, (IMP)tan_hook_vII_6, (IMP)tan_hook_vII_7, (IMP)tan_hook_vII_8, (IMP)tan_hook_vII_9, (IMP)tan_hook_vII_10, (IMP)tan_hook_vII_11, (IMP)tan_hook_vII_12, (IMP)tan_hook_vII_13, (IMP)tan_hook_vII_14, (IMP)tan_hook_vII_15, (IMP)tan_hook_vII_16, (IMP)tan_hook_vII_17, (IMP)tan_hook_vII_18, (IMP)tan_hook_vII_19, (IMP)tan_hook_vII_20, (IMP)tan_hook_vII_21, (IMP)tan_hook_vII_22, (IMP)tan_hook_vII_23, (IMP)tan_hook_vII_24, (IMP)tan_hook_vII_25, (IMP)tan_hook_vII_26, (IMP)tan_hook_vII_27, (IMP)tan_hook_vII_28, (IMP)tan_hook_vII_29, (IMP)tan_hook_vII_30, (IMP)tan_hook_vII_31 };
    return index >= 0 && index < TAN_HOOK_MAX_SLOTS ? entries[index] : NULL;
}

// @@:@  (id)(id, SEL, id)
static id tan_hook_II(id self, SEL _cmd, id p) {
    Class cls = object_getClass(self);
    id (*orig)(id, SEL, id) =
        (id (*)(id, SEL, id))tan_hookOrigFor(cls, _cmd);
    const void *args[1] = { (__bridge const void *)p };
    double td[8]; tan_captureDoubles(td); tan_hookEmit((__bridge const void *)self, cls, _cmd, 1, args, td, 8, NULL);
    id r = orig ? orig(self, _cmd, p) : nil;
    double td2[8]; tan_captureDoubles(td2); tan_hookEmit((__bridge const void *)self, cls, _cmd, 1, args, td2, 8, (__bridge const void *)r);
    return r;
}

// @@:@@  (id)(id, SEL, id, id)
static id tan_hook_III(id self, SEL _cmd, id p1, id p2) {
    Class cls = object_getClass(self);
    id (*orig)(id, SEL, id, id) =
        (id (*)(id, SEL, id, id))tan_hookOrigFor(cls, _cmd);
    const void *args[2] = { (__bridge const void *)p1, (__bridge const void *)p2 };
    double td[8]; tan_captureDoubles(td); tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td, 8, NULL);
    id r = orig ? orig(self, _cmd, p1, p2) : nil;
    double td2[8]; tan_captureDoubles(td2); tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td2, 8, (__bridge const void *)r);
    return r;
}

// @@:{?=[8I]}  (id)(id, SEL, struct{unsigned int x0[8];}) —— registerProcessForAuditToken: 专用
// 32B struct 参数：不打印内容（避免把 struct 当对象），只记执行 + 全零判断
typedef struct { unsigned int x0[8]; } TANAuditTokenArg;
static id tan_hook_RegTok(id self, SEL _cmd, TANAuditTokenArg tok) {
    Class cls = object_getClass(self);
    id (*orig)(id, SEL, TANAuditTokenArg) =
        (id (*)(id, SEL, TANAuditTokenArg))tan_hookOrigFor(cls, _cmd);
    BOOL allZero = YES;
    for (int i = 0; i < 8; i++) { if (tok.x0[i] != 0) { allZero = NO; break; } }
    char buf[160];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] auditToken=%s\n",
             (long long)tv.tv_sec, (int)tv.tv_usec,
             class_getName(cls), sel_getName(_cmd), allZero ? "ALL_ZERO" : "NONZERO");
    tan_hookWriteRaw(buf);
    id r = orig ? orig(self, _cmd, tok) : nil;
    return r;
}

// v@:d  (void)(id, SEL, double) —— 属性 setter（角度/半径/间距等）
static void tan_hook_vD(id self, SEL _cmd, double value) {
    Class cls = object_getClass(self);
    void (*orig)(id, SEL, double) =
        (void (*)(id, SEL, double))tan_hookOrigFor(cls, _cmd);
    double td[8]; tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 0, NULL, td, 8, NULL);
    if (orig) orig(self, _cmd, value);
}

// v@:@B  (void)(id, SEL, id, BOOL)
static void tan_hook_vIB(id self, SEL _cmd, id p, BOOL b) {
    Class cls = object_getClass(self);
    void (*orig)(id, SEL, id, BOOL) =
        (void (*)(id, SEL, id, BOOL))tan_hookOrigFor(cls, _cmd);
    const void *args[2] = { (__bridge const void *)p, (const void *)(uintptr_t)(b ? 1 : 0) };
    double td[8]; tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td, 8, NULL);
    if (orig) orig(self, _cmd, p, b);
}

// v@:@?  (void)(id, SEL, id, block)
// A block is passed as one object pointer in x3. It must not share the
// three-object return-id trampoline used by @@:@@?, because that template
// reads a nonexistent fourth object and returns an object from a void method.
static void tan_hook_vIBlock(id self, SEL _cmd, id p1, id p2) {
    Class cls = object_getClass(self);
    void (*orig)(id, SEL, id, id) =
        (void (*)(id, SEL, id, id))tan_hookOrigFor(cls, _cmd);
    const void *args[2] = {
        (__bridge const void *)p1,
        (__bridge const void *)p2
    };
    double td[8];
    tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td, 8, NULL);
    if (orig) orig(self, _cmd, p1, p2);
}

// @@:{CGPoint=dd}dd@dddddd  —— 原版扇形菜单/表盘初始化专用（记录全部布局参数）
typedef struct { double x, y; } TANFanInitPoint;
static id tan_hook_FanInit(id self, SEL _cmd, TANFanInitPoint loc, double w, double h, id items,
                           double r, double spacing, double iconSz, double itemSpacing,
                           double startAngle, double endAngle) {
    Class cls = object_getClass(self);
    id (*orig)(id, SEL, TANFanInitPoint, double, double, id, double, double,
               double, double, double, double) =
        (id (*)(id, SEL, TANFanInitPoint, double, double, id, double, double,
                double, double, double, double))tan_hookOrigFor(cls, _cmd);
    char buf[512];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf),
             "%lld.%06d [TANHook] -[%s %s] loc=(%.1f,%.1f) w=%.1f h=%.1f items=%p r=%.1f layerSpacing=%.1f iconSize=%.1f itemSpacing=%.1f startAngle=%.1f endAngle=%.1f\n",
             (long long)tv.tv_sec, (int)tv.tv_usec,
             class_getName(cls), sel_getName(_cmd),
             loc.x, loc.y, w, h, items,
             r, spacing, iconSz, itemSpacing, startAngle, endAngle);
    tan_hookWriteRaw(buf);
    id result = orig ? orig(self, _cmd, loc, w, h, items, r, spacing, iconSz,
                            itemSpacing, startAngle, endAngle) : nil;
    return result;
}

// {CGPoint=dd}@:{CGPoint=dd}{CGSize=dd} —— TOJBMETHOD110:canvasSize:（位置计算）
typedef struct { double x, y; } TANLayoutPt;
typedef struct { double w, h; } TANLayoutSz;
static TANLayoutPt tan_hook_PtPtSz(id self, SEL _cmd, TANLayoutPt p, TANLayoutSz sz) {
    Class cls = object_getClass(self);
    TANLayoutPt (*orig)(id, SEL, TANLayoutPt, TANLayoutSz) =
        (TANLayoutPt (*)(id, SEL, TANLayoutPt, TANLayoutSz))tan_hookOrigFor(cls, _cmd);
    char buf[256];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] pt=(%.1f,%.1f) sz=(%.1f,%.1f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd),
             p.x, p.y, sz.w, sz.h);
    tan_hookWriteRaw(buf);
    TANLayoutPt r = orig ? orig(self, _cmd, p, sz) : (TANLayoutPt){0,0};
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] => (%.1f,%.1f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), r.x, r.y);
    tan_hookWriteRaw(buf);
    // 返回值日志只使用已经取得的标量，不读取额外getter或对象description。
    return r;
}

// {CGPoint=dd}@:{CGSize=dd}{CGSize=dd} —— TOJBMETHOD131:canvasSize:
static TANLayoutPt tan_hook_PtSzSz(id self, SEL _cmd, TANLayoutSz a, TANLayoutSz b) {
    Class cls = object_getClass(self);
    TANLayoutPt (*orig)(id, SEL, TANLayoutSz, TANLayoutSz) =
        (TANLayoutPt (*)(id, SEL, TANLayoutSz, TANLayoutSz))tan_hookOrigFor(cls, _cmd);
    char buf[256];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] sz1=(%.1f,%.1f) sz2=(%.1f,%.1f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd),
             a.w, a.h, b.w, b.h);
    tan_hookWriteRaw(buf);
    TANLayoutPt r = orig ? orig(self, _cmd, a, b) : (TANLayoutPt){0,0};
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] => (%.1f,%.1f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), r.x, r.y);
    tan_hookWriteRaw(buf);
    return r;
}

// v@:BB  (void)(id, SEL, BOOL, BOOL) —— 原版 054 单窗策略的两个开关
static void tan_hook_vBB(id self, SEL _cmd, BOOL a, BOOL b) {
    Class cls = object_getClass(self);
    void (*orig)(id, SEL, BOOL, BOOL) =
        (void (*)(id, SEL, BOOL, BOOL))tan_hookOrigFor(cls, _cmd);
    const void *args[2] = {
        (const void *)(uintptr_t)(a ? 1 : 0),
        (const void *)(uintptr_t)(b ? 1 : 0)
    };
    double td[8]; tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td, 8, NULL);
    if (orig) orig(self, _cmd, a, b);
    else ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(self, _cmd, a, b);
}

// {CGSize=dd}@:d —— 原版 031 的尺寸计算（单缩放参数），记录入参与返回值
static TANLayoutSz tan_hook_SzD(id self, SEL _cmd, double scale) {
    Class cls = object_getClass(self);
    TANLayoutSz (*orig)(id, SEL, double) =
        (TANLayoutSz (*)(id, SEL, double))tan_hookOrigFor(cls, _cmd);
    char buf[256];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] scale=%.4f\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), scale);
    tan_hookWriteRaw(buf);
    TANLayoutSz r = orig ? orig(self, _cmd, scale)
                         : ((TANLayoutSz (*)(id, SEL, double))objc_msgSend)(self, _cmd, scale);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] => size=(%.4f,%.4f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), r.w, r.h);
    tan_hookWriteRaw(buf);
    return r;
}

// {CGSize=dd}@:dd —— 031 带最小缩放的重载
static TANLayoutSz tan_hook_SzDD(id self, SEL _cmd, double scale, double minimum) {
    Class cls = object_getClass(self);
    TANLayoutSz (*orig)(id, SEL, double, double) =
        (TANLayoutSz (*)(id, SEL, double, double))tan_hookOrigFor(cls, _cmd);
    char buf[256];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] scale=%.4f minimumScale=%.4f\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), scale, minimum);
    tan_hookWriteRaw(buf);
    TANLayoutSz r = orig ? orig(self, _cmd, scale, minimum)
                         : ((TANLayoutSz (*)(id, SEL, double, double))objc_msgSend)(self, _cmd, scale, minimum);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] => size=(%.4f,%.4f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), r.w, r.h);
    tan_hookWriteRaw(buf);
    return r;
}

// d@:  (double)(id, SEL) —— 原版 251 的惰性值
static double tan_hook_D(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    double (*orig)(id, SEL) = (double (*)(id, SEL))tan_hookOrigFor(cls, _cmd);
    char buf[256];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    double r = orig ? orig(self, _cmd)
                    : ((double (*)(id, SEL))objc_msgSend)(self, _cmd);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] => %.4f\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), r);
    tan_hookWriteRaw(buf);
    return r;
}

// d@:dd  (double)(id, SEL, double, double) —— 原版 028 的缩放夹取
static double tan_hook_DDD(id self, SEL _cmd, double scale, double minimum) {
    Class cls = object_getClass(self);
    double (*orig)(id, SEL, double, double) =
        (double (*)(id, SEL, double, double))tan_hookOrigFor(cls, _cmd);
    char buf[256];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] scale=%.4f minimumScale=%.4f\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), scale, minimum);
    tan_hookWriteRaw(buf);
    double r = orig ? orig(self, _cmd, scale, minimum)
                    : ((double (*)(id, SEL, double, double))objc_msgSend)(self, _cmd, scale, minimum);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] => %.4f\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd), r);
    tan_hookWriteRaw(buf);
    return r;
}

// {CGRect={CGPoint=dd}{CGSize=dd}}@:  —— 原版 274 的 parent/root/主屏 bounds 回退
typedef struct { double x, y, w, h; } TANRect;
static TANRect tan_hook_Rect0(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    TANRect (*orig)(id, SEL) = (TANRect (*)(id, SEL))tan_hookOrigFor(cls, _cmd);
    TANRect r = orig ? orig(self, _cmd)
                     : ((TANRect (*)(id, SEL))objc_msgSend)(self, _cmd);
    char buf[256];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    snprintf(buf, sizeof(buf), "%lld.%06d [TANHook] -[%s %s] => rect=(%.4f,%.4f,%.4f,%.4f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls), sel_getName(_cmd),
             r.x, r.y, r.w, r.h);
    tan_hookWriteRaw(buf);
    return r;
}

// @@:@@@  (id)(id, SEL, id, id, id)   —— 也覆盖 @@:@@?（block 参数同为指针）
static id tan_hook_IIII(id self, SEL _cmd, id p1, id p2, id p3) {
    Class cls = object_getClass(self);
    id (*orig)(id, SEL, id, id, id) =
        (id (*)(id, SEL, id, id, id))tan_hookOrigFor(cls, _cmd);
    const void *args[3] = { (__bridge const void *)p1, (__bridge const void *)p2, (__bridge const void *)p3 };
    double td[8]; tan_captureDoubles(td); tan_hookEmit((__bridge const void *)self, cls, _cmd, 3, args, td, 8, NULL);
    id r = orig ? orig(self, _cmd, p1, p2, p3) : nil;
    double td2[8]; tan_captureDoubles(td2); tan_hookEmit((__bridge const void *)self, cls, _cmd, 3, args, td2, 8, (__bridge const void *)r);
    return r;
}

// B@:@@  (BOOL)(id, SEL, id, id)
// Covers gesture delegate decisions such as
// gestureRecognizer:shouldReceiveTouch:. The hook body remains C-only and
// records pointer/class information without invoking object methods.
static BOOL tan_hook_BII(id self, SEL _cmd, id p1, id p2) {
    Class cls = object_getClass(self);
    BOOL (*orig)(id, SEL, id, id) =
        (BOOL (*)(id, SEL, id, id))tan_hookOrigFor(cls, _cmd);
    const void *args[2] = {
        (__bridge const void *)p1,
        (__bridge const void *)p2
    };
    double td[8];
    tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td, 8, NULL);
    BOOL result = orig ? orig(self, _cmd, p1, p2) : NO;
    double td2[8];
    tan_captureDoubles(td2);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td2, 8,
                 (const void *)(uintptr_t)(result ? 1 : 0));
    return result;
}

// B@:@ —— gestureRecognizerShouldBegin: (BOOL)(id, SEL, id)
static BOOL tan_hook_BI(id self, SEL _cmd, id p1) {
    Class cls = object_getClass(self);
    BOOL (*orig)(id, SEL, id) = (BOOL (*)(id, SEL, id))tan_hookOrigFor(cls, _cmd);
    const void *args[1] = { (__bridge const void *)p1 };
    double td[8]; tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 1, args, td, 8, NULL);
    BOOL result = orig ? orig(self, _cmd, p1) : NO;
    double td2[8]; tan_captureDoubles(td2);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 1, args, td2, 8,
                 (const void *)(uintptr_t)(result ? 1 : 0));
    return result;
}

// B@:@B —— UIApplication launchApplicationWithIdentifier:suspended:
static BOOL tan_hook_BIB(id self, SEL _cmd, id p1, BOOL p2) {
    Class cls = object_getClass(self);
    BOOL (*orig)(id, SEL, id, BOOL) =
        (BOOL (*)(id, SEL, id, BOOL))tan_hookOrigFor(cls, _cmd);
    const void *args[2] = {
        (__bridge const void *)p1,
        (const void *)(uintptr_t)(p2 ? 1 : 0)
    };
    double td[8];
    tan_captureDoubles(td);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td, 8, NULL);
    BOOL result = orig ? orig(self, _cmd, p1, p2) : NO;
    double td2[8];
    tan_captureDoubles(td2);
    tan_hookEmit((__bridge const void *)self, cls, _cmd, 2, args, td2, 8,
                 (const void *)(uintptr_t)(result ? 1 : 0));
    return result;
}

// v@:{CGPoint=dd} —— void method taking one CGPoint, e.g. touch handlers.
static void tan_hook_vPoint(id self, SEL _cmd, TANLayoutPt point) {
    Class cls = object_getClass(self);
    void (*orig)(id, SEL, TANLayoutPt) =
        (void (*)(id, SEL, TANLayoutPt))tan_hookOrigFor(cls, _cmd);
    char line[256]; struct timeval tv; gettimeofday(&tv, NULL);
    snprintf(line, sizeof(line), "%lld.%06d [TANHook] -[%s %s] point=(%.3f,%.3f)\\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls),
             sel_getName(_cmd), point.x, point.y);
    tan_hookWriteRaw(line);
    if (orig) orig(self, _cmd, point);
}

// @@:{CGPoint=dd}@  (id)(id, SEL, CGPoint, id) —— hitTest:withEvent: / 命中点取对象。
// CGPoint 是 2×double 的 HFA，按 ABI 走 d0/d1；event 仍在 x2，返回值在 x0，
// 因此必须用真实 CGPoint 结构做原型，不能把它当通用寄存器参数。
static id tan_hook_IPointI(id self, SEL _cmd, TANLayoutPt point, id event) {
    Class cls = object_getClass(self);
    id (*orig)(id, SEL, TANLayoutPt, id) =
        (id (*)(id, SEL, TANLayoutPt, id))tan_hookOrigFor(cls, _cmd);
    char line[256]; struct timeval tv; gettimeofday(&tv, NULL);
    snprintf(line, sizeof(line), "%lld.%06d [TANHook] -[%s %s] point=(%.3f,%.3f) event=%p\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls),
             sel_getName(_cmd), point.x, point.y, (__bridge void *)event);
    tan_hookWriteRaw(line);
    id r = orig ? orig(self, _cmd, point, event) : nil;
    return r;
}

// B@:{CGPoint=dd}@  (BOOL)(id, SEL, CGPoint, id) —— pointInside:withEvent:。
// BOOL 返回走 w0；参数排布与 hitTest 相同（CGPoint 在 d0/d1，event 在 x2）。
static BOOL tan_hook_BPointI(id self, SEL _cmd, TANLayoutPt point, id event) {
    Class cls = object_getClass(self);
    BOOL (*orig)(id, SEL, TANLayoutPt, id) =
        (BOOL (*)(id, SEL, TANLayoutPt, id))tan_hookOrigFor(cls, _cmd);
    char line[256]; struct timeval tv; gettimeofday(&tv, NULL);
    snprintf(line, sizeof(line), "%lld.%06d [TANHook] -[%s %s] point=(%.3f,%.3f) event=%p\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls),
             sel_getName(_cmd), point.x, point.y, (__bridge void *)event);
    tan_hookWriteRaw(line);
    return orig ? orig(self, _cmd, point, event) : NO;
}

// @@:{CGPoint=dd}  (id)(id, SEL, CGPoint) —— 单 CGPoint 取对象（如 viewForPoint:）。
static id tan_hook_IPoint(id self, SEL _cmd, TANLayoutPt point) {
    Class cls = object_getClass(self);
    id (*orig)(id, SEL, TANLayoutPt) =
        (id (*)(id, SEL, TANLayoutPt))tan_hookOrigFor(cls, _cmd);
    char line[256]; struct timeval tv; gettimeofday(&tv, NULL);
    snprintf(line, sizeof(line), "%lld.%06d [TANHook] -[%s %s] point=(%.3f,%.3f)\n",
             (long long)tv.tv_sec, (int)tv.tv_usec, class_getName(cls),
             sel_getName(_cmd), point.x, point.y);
    tan_hookWriteRaw(line);
    id r = orig ? orig(self, _cmd, point) : nil;
    return r;
}

static IMP tan_hookImpForEncoding(const char *enc) {
    if (!enc) return NULL;
    NSString *s = [NSString stringWithUTF8String:enc];
    if ([s isEqualToString:@"v@:"]) return (IMP)tan_hook_v;
    if ([s isEqualToString:@"v@:B"]) return (IMP)tan_hook_vB;
    if ([s isEqualToString:@"v@:@"]) return (IMP)tan_hook_vI;
    if ([s isEqualToString:@"v@:d"]) return (IMP)tan_hook_vD;
    if ([s isEqualToString:@"v@:@B"]) return (IMP)tan_hook_vIB;
    if ([s isEqualToString:@"@@:{CGPoint=dd}dd@dddddd"]) return (IMP)tan_hook_FanInit;
    if ([s isEqualToString:@"{CGPoint=dd}@:{CGPoint=dd}{CGSize=dd}"]) return (IMP)tan_hook_PtPtSz;
    if ([s isEqualToString:@"{CGPoint=dd}@:{CGSize=dd}{CGSize=dd}"]) return (IMP)tan_hook_PtSzSz;
    if ([s isEqualToString:@"@@:@"]) return (IMP)tan_hook_II;
    if ([s isEqualToString:@"@@:@@"]) return (IMP)tan_hook_III;
    if ([s isEqualToString:@"@@:@@@"]) return (IMP)tan_hook_IIII;
    if ([s isEqualToString:@"@@:@@?"]) return (IMP)tan_hook_IIII;
    if ([s isEqualToString:@"v@:@?"]) return (IMP)tan_hook_vIBlock;
    if ([s isEqualToString:@"B@:@@"]) return (IMP)tan_hook_BII;
    if ([s isEqualToString:@"B@:@"]) return (IMP)tan_hook_BI;
    if ([s isEqualToString:@"B@:@B"]) return (IMP)tan_hook_BIB;
    if ([s isEqualToString:@"v@:{CGPoint=dd}"]) return (IMP)tan_hook_vPoint;
    // 命中测试链：hitTest:withEvent: / pointInside:withEvent: / 单 CGPoint 取对象
    if ([s isEqualToString:@"@@:{CGPoint=dd}@"]) return (IMP)tan_hook_IPointI;
    if ([s isEqualToString:@"B@:{CGPoint=dd}@"]) return (IMP)tan_hook_BPointI;
    if ([s isEqualToString:@"@@:{CGPoint=dd}"]) return (IMP)tan_hook_IPoint;
    // 原版 054/031/251/028 的返回/参数形态：两个 BOOL、CGSize 返回、double 返回
    if ([s isEqualToString:@"v@:BB"]) return (IMP)tan_hook_vBB;
    if ([s isEqualToString:@"{CGSize=dd}@:d"]) return (IMP)tan_hook_SzD;
    if ([s isEqualToString:@"{CGSize=dd}@:dd"]) return (IMP)tan_hook_SzDD;
    if ([s isEqualToString:@"d@:"]) return (IMP)tan_hook_D;
    if ([s isEqualToString:@"d@:dd"]) return (IMP)tan_hook_DDD;
    if ([s isEqualToString:@"{CGRect={CGPoint=dd}{CGSize=dd}}@:"]) return (IMP)tan_hook_Rect0;
    // 原子返回类型前缀（V 表示原子对象）与普通 id 相同 ABI
    if ([s isEqualToString:@"Vv@:@"]) return (IMP)tan_hook_vI;
    if ([s isEqualToString:@"V@@:@"]) return (IMP)tan_hook_II;
    // handleForPredicate:error: 签名 @@:@o^@ —— @o 是 out id（与 id 同寄存器），映射 @@:@@
    if ([s isEqualToString:@"@@:@o^@"]) return (IMP)tan_hook_III;
    // registerProcessForAuditToken: 签名 @@:{?=[8I]} —— 32B struct 参数
    if ([s isEqualToString:@"@@:{?=[8I]}"]) return (IMP)tan_hook_RegTok;
    return NULL;
}

static NSString *tan_hookSigDesc(const char *enc) {
    NSString *s = [NSString stringWithUTF8String:enc ?: ""];
    NSArray *known = @[@"v@:", @"v@:B", @"v@:@", @"v@:@@", @"v@:@B", @"@@:@", @"@@:@@", @"@@:@@@", @"@@:@@?", @"v@:@?", @"B@:@@", @"B@:@", @"B@:@B", @"v@:{CGPoint=dd}", @"@@:{CGPoint=dd}@", @"B@:{CGPoint=dd}@", @"@@:{CGPoint=dd}", @"Vv@:@", @"V@@:@", @"@@:@o^@", @"@@:{?=[8I]}", @"@@:{CGPoint=dd}dd@dddddd", @"v@:BB", @"{CGSize=dd}@:d", @"{CGSize=dd}@:dd", @"d@:", @"d@:dd", @"{CGRect={CGPoint=dd}{CGSize=dd}}@:"];
    if ([known containsObject:s]) return s;
    return [NSString stringWithFormat:@"UNKNOWN(%@)", s];
}

#pragma mark - 持久化（CFPreferences：hook 列表自动恢复）

static NSString *tan_hookPrefKey(void) { return @"ODebugHookList"; }

// 前向声明（TANHookAutoRestore 在其定义之前调用）
static BOOL tan_hookMethodWithExpiry(Class cls, SEL sel, time_t expiresAt, NSString **err);
static BOOL tan_unhookMethod(Class cls, SEL sel, NSString **err);
static void tan_scheduleHookExpiry(Class cls, SEL sel, time_t expiresAt);

static void tan_hookPersist(void) {
#ifdef TAN_HOOK_METADATA_FIXTURE
    return; // 主机 fixture 真实 swizzle，不写当前用户的持久 hook 配置。
#endif
    @try {
        pthread_mutex_lock(&tan_hookMutex);
        NSMutableArray *list = [NSMutableArray array];
        for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
            TANHookSlot *s = &tan_hookSlots[i];
            if (!s->inUse) continue;
            NSString *entry = [NSString stringWithFormat:@"%@|%@|%lld",
                               NSStringFromClass(s->cls),
                               NSStringFromSelector(s->sel),
                               (long long)s->expiresAt];
            [list addObject:entry];
        }
        pthread_mutex_unlock(&tan_hookMutex);
        CFPreferencesSetAppValue((__bridge CFStringRef)tan_hookPrefKey(),
                                 (__bridge CFPropertyListRef)list,
                                 CFSTR("com.tanyou.odebug"));
        CFPreferencesAppSynchronize(CFSTR("com.tanyou.odebug"));
    } @catch (NSException *e) {}
}

// ODebug 注入时调用：自动恢复上次挂载的 hook（SpringBoard 重启后不丢）
// 逃生开关：com.tanyou.odebug/ODebugHookEnabled == NO 时跳过恢复（崩溃循环时用
// `defaults write com.tanyou.odebug ODebugHookEnabled -bool NO` 关闭）
void TANHookAutoRestore(void) {
    @try {
        CFBooleanRef enabled = (CFBooleanRef)CFPreferencesCopyAppValue(CFSTR("ODebugHookEnabled"),
                                                                       CFSTR("com.tanyou.odebug"));
        if (enabled != NULL) {
            if (CFGetTypeID(enabled) == CFBooleanGetTypeID() && !CFBooleanGetValue(enabled)) {
                CFRelease(enabled);
                tan_hookLogC("AUTORESTORE disabled (ODebugHookEnabled=NO)\n");
                return;
            }
            CFRelease(enabled);
        }
        CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)tan_hookPrefKey(),
                                                        CFSTR("com.tanyou.odebug"));
        if (!v) return;
        NSArray *list = (__bridge_transfer NSArray *)v;
        if (![list isKindOfClass:[NSArray class]]) return;
        for (NSString *entry in list) {
            if (![entry isKindOfClass:[NSString class]]) continue;
            NSArray *parts = [entry componentsSeparatedByString:@"|"];
            if (parts.count < 2) continue;
            time_t expiresAt = parts.count >= 3 ? (time_t)[parts[2] longLongValue] : 0;
            time_t now = time(NULL);
            if (expiresAt > 0 && expiresAt <= now) {
                tan_hookLogC("AUTORESTORE skip expired %s|%s expiresAt=%lld\n",
                    [parts[0] UTF8String], [parts[1] UTF8String], (long long)expiresAt);
                continue;
            }
            NSString *err = nil;
            Class cls = nil;
            if ([parts[0] hasPrefix:@"+"]) {
                cls = objc_getMetaClass([parts[0] substringFromIndex:1].UTF8String);
            } else {
                cls = NSClassFromString(parts[0]);
            }
            if (!cls) { tan_hookLogC("AUTORESTORE skip %s (class missing)\n", [parts[0] UTF8String]); continue; }
            if (tan_hookMethodWithExpiry(cls, NSSelectorFromString(parts[1]), expiresAt, &err)) {
                tan_hookLogC("AUTORESTORE hooked %s|%s\n", [parts[0] UTF8String], [parts[1] UTF8String]);
            } else {
                tan_hookLogC("AUTORESTORE fail %s|%s (%s)\n", [parts[0] UTF8String], [parts[1] UTF8String],
                             err ? [err UTF8String] : "?");
            }
        }
    } @catch (NSException *e) {}
}

#pragma mark - hook / unhook

static BOOL tan_hookMethodWithExpiry(Class cls, SEL sel, time_t expiresAt, NSString **err) {
    Method m = class_getInstanceMethod(cls, sel);
    if (m == NULL) {
        *err = [NSString stringWithFormat:@"%@ 没有实例方法 %@", NSStringFromClass(cls), NSStringFromSelector(sel)];
        return NO;
    }
    // arm64 type encoding 带偏移（如 v16@0:8），逐段重建规范签名（v@:B 形式）
    char buf[256];
    NSMutableString *normSig = [NSMutableString string];
    method_getReturnType(m, buf, sizeof(buf));
    [normSig appendFormat:@"%s", buf];
    unsigned int argc = method_getNumberOfArguments(m);
    for (unsigned int i = 0; i < argc; i++) {
        method_getArgumentType(m, i, buf, sizeof(buf));
        [normSig appendFormat:@"%s", buf];
    }
    const char *enc = [normSig UTF8String];
    BOOL isVII = strcmp(enc, "v@:@@") == 0;
    IMP newImp = isVII ? tan_hook_vIIForIndex(0) : tan_hookImpForEncoding(enc);
    if (newImp == NULL) {
        *err = [NSString stringWithFormat:@"签名 %@ 不在模板内（支持 v@: v@:B v@:@ v@:@@ @@:@ @@:@@ @@:@@@ @@:@@? v@:@? B@:@@ v@:BB {CGSize=dd}@:d {CGSize=dd}@:dd d@: d@:dd {CGRect={CGPoint=dd}{CGSize=dd}}@: v@:{CGPoint=dd} @@:{CGPoint=dd}@ B@:{CGPoint=dd}@ @@:{CGPoint=dd}）",
                tan_hookSigDesc(enc)];
        return NO;
    }
    IMP rawImp = method_getImplementation(m);   // unhook 用
    IMP origImp = NULL;

    const BOOL startsLogSession = tan_hookActiveCount() == 0;
    if (startsLogSession) {
        tan_hookMarkLogSessionStart();
    }

    // 先持锁检查重复项和槽位，再执行 swizzle。旧实现先 hook 后检查，
    // 重复 hook 或槽位耗尽时会留下 !hook list 不可见、!hook clear 无法
    // 恢复的真实 hook，属于直接破坏宿主的安全缺陷。
    pthread_mutex_lock(&tan_hookMutex);
    int idx = tan_hookSlotIndex(cls, sel);
    if (idx >= 0) {
        pthread_mutex_unlock(&tan_hookMutex);
        *err = @"已 hook 过";
        return NO;
    }
    // 同 selector 的祖先/派生类不可层叠安装；检查在持锁状态及 MSHook 前完成。
    for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
        TANHookSlot *other = &tan_hookSlots[i];
        if (!other->inUse || other->sel != sel) continue;
        BOOL related = NO;
        for (Class c = class_getSuperclass(cls); c; c = class_getSuperclass(c))
            if (c == other->cls) { related = YES; break; }
        for (Class c = class_getSuperclass(other->cls); c; c = class_getSuperclass(c))
            if (c == cls) { related = YES; break; }
        if (related) {
            pthread_mutex_unlock(&tan_hookMutex);
            *err = @"同 selector 的继承类已有活跃 hook";
            return NO;
        }
    }
    idx = tan_hookFreeSlot();
    if (idx < 0) {
        pthread_mutex_unlock(&tan_hookMutex);
        *err = isVII ? @"v@:@@ 永久槽已耗尽（进程内最多 32 次）" : @"槽位已满";
        return NO;
    }
    if (isVII) newImp = tan_hook_vIIForIndex(idx);
    TANHookSlot *s = &tan_hookSlots[idx];
    if (isVII) {
        // swizzle 前先保留 owner/SEL/原 IMP；即使安装失败此槽也不再重分配。
        s->retiredVII = 1;
        s->cls = cls; s->sel = sel;
        s->rawImp = rawImp;
        __atomic_store_n(&s->origTramp, rawImp, __ATOMIC_RELEASE);
        snprintf(s->sig, sizeof(s->sig), "%s", enc);
        __sync_synchronize();
        s->inUse = 1;
    }

    MSHookMessageEx(cls, sel, newImp, &origImp);
    if (origImp == NULL || origImp == newImp) {
        // 某些 substrate 失败路径可能已经替换实现但未返回 trampoline。
        // fail-closed 恢复原始 IMP，避免留下不可追踪的方法改写。
        method_setImplementation(m, rawImp);
        if (isVII) s->inUse = 0;
        pthread_mutex_unlock(&tan_hookMutex);
        *err = [NSString stringWithFormat:@"MSHookMessageEx 失败 %@.%@", NSStringFromClass(cls), NSStringFromSelector(sel)];
        return NO;
    }
    s->cls = cls;
    s->sel = sel;
    if (isVII) __atomic_store_n(&s->origTramp, origImp, __ATOMIC_RELEASE);
    else s->origTramp = origImp;
    s->rawImp = rawImp;
    s->expiresAt = expiresAt;
    snprintf(s->sig, sizeof(s->sig), "%s", enc);
    __sync_synchronize();
    s->inUse = 1;
    pthread_mutex_unlock(&tan_hookMutex);
    tan_hookLogC("HOOKED %s%s|%s (%s)\n",
                 class_isMetaClass(cls) ? "+" : "", class_getName(cls), sel_getName(sel), enc);
    tan_hookPersist();
    tan_scheduleHookExpiry(cls, sel, expiresAt);
    return YES;
}

static BOOL tan_unhookMethod(Class cls, SEL sel, NSString **err) {
    pthread_mutex_lock(&tan_hookMutex);
    int idx = tan_hookSlotIndex(cls, sel);
    if (idx < 0) { pthread_mutex_unlock(&tan_hookMutex); *err = @"未 hook"; return NO; }
    TANHookSlot *s = &tan_hookSlots[idx];
    IMP rawImp = s->rawImp;
    Method m = class_getInstanceMethod(cls, sel);
    if (m != NULL) method_setImplementation(m, rawImp);
    __sync_synchronize();
    // 已进入旧 hook body 的调用仍可读到 origTramp；新调用从 method 直接走 rawImp。
    s->inUse = 0;
    s->expiresAt = 0;
    pthread_mutex_unlock(&tan_hookMutex);
    tan_hookLogC("UNHOOKED %s%s|%s\n",
                 class_isMetaClass(cls) ? "+" : "", class_getName(cls), sel_getName(sel));
    tan_hookPersist();
    return YES;
}

static BOOL tan_expireHook(Class cls, SEL sel, time_t expectedExpiry) {
    pthread_mutex_lock(&tan_hookMutex);
    int idx = tan_hookSlotIndex(cls, sel);
    if (idx < 0 || tan_hookSlots[idx].expiresAt != expectedExpiry) {
        pthread_mutex_unlock(&tan_hookMutex);
        return NO;
    }
    TANHookSlot *slot = &tan_hookSlots[idx];
    Method method = class_getInstanceMethod(cls, sel);
    if (method != NULL) method_setImplementation(method, slot->rawImp);
    __sync_synchronize();
    slot->inUse = 0;
    slot->expiresAt = 0;
    pthread_mutex_unlock(&tan_hookMutex);
    tan_hookLogC("TTL_EXPIRED %s%s|%s expiresAt=%lld\n",
        class_isMetaClass(cls) ? "+" : "", class_getName(cls), sel_getName(sel),
        (long long)expectedExpiry);
    tan_hookPersist();
    return YES;
}

static void tan_scheduleHookExpiry(Class cls, SEL sel, time_t expiresAt) {
    if (expiresAt <= 0) return;
    time_t now = time(NULL);
    int64_t delay = expiresAt > now ? (int64_t)(expiresAt - now) : 0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        tan_expireHook(cls, sel, expiresAt);
    });
}

static int tan_unhookAll(void) {
    int restored = 0;
    pthread_mutex_lock(&tan_hookMutex);
    for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
        TANHookSlot *s = &tan_hookSlots[i];
        if (!s->inUse) continue;
        Method m = class_getInstanceMethod(s->cls, s->sel);
        if (m != NULL) method_setImplementation(m, s->rawImp);
        s->inUse = 0;
        s->expiresAt = 0;
        __sync_synchronize();
        restored++;
    }
    pthread_mutex_unlock(&tan_hookMutex);
    if (restored) {
        tan_hookLogC("UNHOOKED_ALL count=%d\n", restored);
        tan_hookPersist();
    }
    return restored;
}

static NSString *tan_hookList(void) {
    NSMutableString *r = [NSMutableString string];
    pthread_mutex_lock(&tan_hookMutex);
    int n = 0;
    for (int i = 0; i < TAN_HOOK_MAX_SLOTS; i++) {
        TANHookSlot *s = &tan_hookSlots[i];
        if (!s->inUse) continue;
        n++;
        long long remaining = s->expiresAt > 0
            ? (long long)MAX(0, s->expiresAt - time(NULL)) : 0;
        [r appendFormat:@"%s%s|%s (%s)%@\n",
            class_isMetaClass(s->cls) ? "+" : "", class_getName(s->cls),
            sel_getName(s->sel), s->sig,
            s->expiresAt > 0
                ? [NSString stringWithFormat:@" ttl=%llds expiresAt=%lld",
                   remaining, (long long)s->expiresAt]
                : @""];
    }
    pthread_mutex_unlock(&tan_hookMutex);
    if (n == 0) return @"(无活跃 hook)";
    return r;
}

static NSString *tan_hookLogRead(NSInteger lines) {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in @[@"/var/jb/tmp/ODebugHook.log",
                             @"/tmp/ODebugHook.log",
                             @"/var/jb/var/mobile/Documents/ODebugHook.log",
                             @"/var/mobile/Documents/ODebugHook.log"]) {
        if (![fm fileExistsAtPath:path]) continue;
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
        if (handle == nil) return [NSString stringWithFormat:@"(读 %@ 失败)", path];
        NSData *window = nil;
        @try {
            unsigned long long size = [handle seekToEndOfFile];
            unsigned long long start =
                tan_hookLogSessionOffset > 0 &&
                (unsigned long long)tan_hookLogSessionOffset <= size
                    ? (unsigned long long)tan_hookLogSessionOffset : 0;
            [handle seekToFileOffset:start];
            window = [handle readDataToEndOfFile];
        } @catch (NSException *exception) {
            [handle closeFile];
            return [NSString stringWithFormat:@"(读 %@ 失败: %@)", path, exception.reason];
        }
        [handle closeFile];
        NSString *all = [[NSString alloc] initWithData:window encoding:NSUTF8StringEncoding];
        if (all == nil) return [NSString stringWithFormat:@"(解码 %@ 失败)", path];
        NSArray *ls = [all componentsSeparatedByString:@"\n"];
        if (lines > 0 && (NSInteger)ls.count > lines) {
            ls = [ls subarrayWithRange:NSMakeRange(ls.count - lines, lines)];
        }
        return [NSString stringWithFormat:@"[%@] sessionOffset=%lld\n%@",
                path, (long long)tan_hookLogSessionOffset,
                [ls componentsJoinedByString:@"\n"]];
    }
    return @"(日志文件不存在；先 !hook 再操作)";
}

#pragma mark - 命令入口

BOOL TANHookHandleCommand(int fd, NSString *raw) {
    if ([raw hasPrefix:@"!hook"]) {
        NSString *rest = [[raw substringFromIndex:5] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([rest isEqualToString:@"clear"]) {
            int restored = tan_unhookAll();
            tan_sendRsp(fd, [NSString stringWithFormat:@"OK: 已恢复 %d 个 hook", restored]);
            return YES;
        }
        if ([rest isEqualToString:@"list"]) {
            tan_sendRsp(fd, tan_hookList());
            return YES;
        }
        if ([rest hasPrefix:@"log"]) {
            NSInteger lines = 0;
            NSScanner *sc = [NSScanner scannerWithString:rest];
            [sc scanString:@"log" intoString:NULL];
            [sc scanInteger:&lines];
            tan_sendRsp(fd, tan_hookLogRead(lines));
            return YES;
        }
        NSArray *parts = [rest componentsSeparatedByString:@" "];
        parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        NSUInteger ttl = 0;
        if (parts.count == 4 && [parts[2] isEqualToString:@"--ttl"]) {
            ttl = (NSUInteger)MAX(0, [parts[3] integerValue]);
            parts = @[parts[0], parts[1]];
        } else if (parts.count == 3 && [parts[2] hasPrefix:@"ttl="]) {
            ttl = (NSUInteger)MAX(0, [[parts[2] substringFromIndex:4] integerValue]);
            parts = @[parts[0], parts[1]];
        }
        if (parts.count != 2) { tan_sendRsp(fd, @"用法: !hook <类名> <方法名> [--ttl 秒] 或 !hook list|clear / !hook log [行数]（类方法用 + 前缀）"); return YES; }
        NSString *displayClass = parts[0];
        NSString *clsName = displayClass;
        Class cls = nil;
        if ([clsName hasPrefix:@"+"]) {
            clsName = [clsName substringFromIndex:1];
            cls = objc_getMetaClass(clsName.UTF8String);
        } else {
            cls = NSClassFromString(clsName);
        }
        if (!cls) { tan_sendRsp(fd, [NSString stringWithFormat:@"类 %@ 不存在", parts[0]]); return YES; }
        SEL hookSelector = NSSelectorFromString(parts[1]);
        time_t expiresAt = ttl > 0 ? time(NULL) + (time_t)ttl : 0;
        NSString *err = nil;
        BOOL ok = tan_hookMethodWithExpiry(cls, hookSelector, expiresAt, &err);
        NSString *hint = ok ? TANIdxHintForSelector(displayClass, parts[1]) : nil;
        NSString *response = ok
            ? [NSString stringWithFormat:@"OK: 已 hook %@.%@%@", displayClass, parts[1],
               ttl > 0 ? [NSString stringWithFormat:@"（%lu 秒后自动恢复）", (unsigned long)ttl] : @""]
            : [NSString stringWithFormat:@"FAIL: %@", err];
        if (hint.length) response = [response stringByAppendingFormat:@"\n%@", hint];
        tan_sendRsp(fd, response);
        return YES;
    }
    if ([raw hasPrefix:@"!unhook"]) {
        NSString *rest = [[raw substringFromIndex:7] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSArray *parts = [rest componentsSeparatedByString:@" "];
        parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count != 2) { tan_sendRsp(fd, @"用法: !unhook <类名> <方法名>"); return YES; }
        NSString *clsName = parts[0];
        Class cls = nil;
        if ([clsName hasPrefix:@"+"]) {
            clsName = [clsName substringFromIndex:1];
            cls = objc_getMetaClass(clsName.UTF8String);
        } else {
            cls = NSClassFromString(clsName);
        }
        if (!cls) { tan_sendRsp(fd, [NSString stringWithFormat:@"类 %@ 不存在", parts[0]]); return YES; }
        NSString *err = nil;
        BOOL ok = tan_unhookMethod(cls, NSSelectorFromString(parts[1]), &err);
        tan_sendRsp(fd, ok ? [NSString stringWithFormat:@"OK: 已恢复 %@.%@", parts[0], parts[1]] : [NSString stringWithFormat:@"FAIL: %@", err]);
        return YES;
    }
    return NO;
}

#pragma mark - 复刻索引对接（!idx）

// 规范化签名：直接复用 hook 安装时的重建逻辑，避免两套 ABI 判断。
NSString *TANHookNormalizedSignature(Class cls, SEL sel) {
    if (cls == Nil || sel == NULL) return nil;
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) return nil;
    char buf[256];
    NSMutableString *signature = [NSMutableString string];
    method_getReturnType(method, buf, sizeof(buf));
    [signature appendFormat:@"%s", buf];
    unsigned int argc = method_getNumberOfArguments(method);
    for (unsigned int index = 0; index < argc; index++) {
        method_getArgumentType(method, index, buf, sizeof(buf));
        [signature appendFormat:@"%s", buf];
    }
    return signature;
}

BOOL TANHookSupportsSignature(NSString *encoding) {
    if (encoding.length == 0) return NO;
    return tan_hookImpForEncoding(encoding.UTF8String) != NULL;
}

NSString *TANHookLogTailText(NSInteger lines) {
    return tan_hookLogRead(lines);
}
