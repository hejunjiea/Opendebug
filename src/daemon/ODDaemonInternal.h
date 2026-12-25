//
// ODDaemonInternal.h — odebugd 拆分后的共享声明（仅 daemon 内部使用）
//
#ifndef OD_DAEMON_INTERNAL_H
#define OD_DAEMON_INTERNAL_H
#import <Foundation/Foundation.h>
#import "ODChannel.h"
#import "ODLayoutRescue.h"
#import "ODRescueTransactions.h"
#import "ODCapability.h"
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <dirent.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <ptrauth.h>
#include <errno.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <netinet/in.h>
#include <notify.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <sys/utsname.h>
#include <unistd.h>
extern char **environ;
extern kern_return_t mach_vm_allocate(vm_map_t, mach_vm_address_t *, mach_vm_size_t, int);
extern kern_return_t mach_vm_deallocate(vm_map_t, mach_vm_address_t, mach_vm_size_t);
extern kern_return_t mach_vm_protect(vm_map_t, mach_vm_address_t, mach_vm_size_t, boolean_t, vm_prot_t);
extern kern_return_t mach_vm_write(vm_map_t, mach_vm_address_t, vm_offset_t, mach_msg_type_number_t);
extern kern_return_t mach_vm_read_overwrite(vm_map_t, mach_vm_address_t, mach_vm_size_t, mach_vm_address_t, mach_vm_size_t *);
extern NSString *gJbroot;
extern NSString *gLogPath;
extern time_t gStartedAt;
extern int gPort;
extern int gBindAny;
extern NSString *gVersion;
extern volatile int gAutoInject;
extern pthread_mutex_t gInjLock;
extern volatile time_t gExpectedSbRestart;
extern pthread_mutex_t gVcLock;
extern NSMutableString *gVcDump;
extern const char kODebugResponseEnd[];

typedef struct { uint64_t loadAddr; uint64_t pathAddr; char path[512]; } odbg_image_t;
#if __has_feature(ptrauth_calls)
#define ODBG_PC_FIELD(ts) ((uint64_t)(uintptr_t)(ts).__opaque_pc)
#else
#define ODBG_PC_FIELD(ts) ((uint64_t)(uintptr_t)(ts).__pc)
#endif
#define ODBG_PAYLOAD_CODE_OFF   0x0
#define ODBG_PAYLOAD_DATA_OFF   0x4000
#define ODBG_PAYLOAD_STACK_OFF  0x8000
#define ODBG_PAYLOAD_STACK_SIZE 0x40000
#define ODBG_PAYLOAD_SIZE       (ODBG_PAYLOAD_STACK_OFF + ODBG_PAYLOAD_STACK_SIZE)
#define ODBG_D_TASK         0
#define ODBG_D_MACH_THREAD  4
#define ODBG_D_RECV_PORT    8
#define ODBG_D_PTHREAD_RC   12
#define ODBG_D_ENTRY_HIT    16
#define ODBG_D_DLOPEN_RC    24
#define ODBG_D_ROUTINE_DONE 32
#define ODBG_D_THREAD_SLOT  40
#define ODBG_D_MSG          48
#define ODBG_D_MSGH_LOCAL_PORT (ODBG_D_MSG + 12)
#define ODBG_D_DLERR_PTR    88
#define ODBG_D_PATH         96
#define ODBG_DATA_BYTES     (ODBG_D_PATH + 1024)

NSString *odbgDefaultPluginPath(void);
void applog(NSString *fmt, ...);
void odbgCrashHandler(int sig);
void odbgUncaughtExceptionHandler(NSException *e);
void odbgInstallCrashHandlers(void);
NSString *jbrootFromPath(const char *path);
NSString *findJbroot(void);
NSString *markerPath(void);
NSString *legacyMarkerPath(void);
NSString *markerLinkPath(void);
NSString *earlyRescuePlistPath(void);
NSString *earlyRescueTemplatePath(void);
void restoreEarlyRescuePlist(void);
void installStableRescueHelper(void);
NSString *trim(NSString *s);
NSString *stringFromFile(NSString *path, NSUInteger cap);
NSString *tailFileFromEnd(NSString *path, NSUInteger cap);
NSString *describePath(NSString *path);
pid_t pidOfName(const char *name);
NSString *allProcs(NSString *filter);
NSString *listDir(NSString *path);
int spawnUserspaceReboot(NSString **detail);
NSString *layoutCacheTimestamp(void);
NSString *bootSessionIdentifier(void);
NSString *layoutFileTypeLabel(NSString *type);
BOOL safeModeMarkersAbsent(void);
NSString *cmdUserspaceReboot(NSString *arg);
NSString *cmdLayout(NSString *arg);
NSString *markerStatusLine(NSString *path, NSString *label);
BOOL writeMarker(NSString *tag, NSString **err);
NSString *cmdSafe(NSString *arg);
NSString *cmdTaskProbe(NSString *arg);
BOOL vmRead(task_t task, mach_vm_address_t addr, void *buf, size_t len);
int remoteImages(task_t task, odbg_image_t **out);
uint64_t stripPAC(uint64_t v);
uint64_t remoteSymbol(task_t task, odbg_image_t *imgs, int n, const char *imageMatch, const char *sym);
void emitMov64(uint32_t *p, int *n, int rd, uint64_t val);
void *odbgSignPC(uint64_t raw);
void *odbgSignLR(uint64_t raw);
void *odbgPreSignedPC(uint64_t raw);
void *odbgPreSignedLR(uint64_t raw);
void *odbgSignSP(uint64_t raw);
void emitInsn(uint32_t *p, int *n, uint32_t insn);
void emitAddImm(uint32_t *p, int *n, int rd, int rn, uint32_t imm);
void __attribute__((unused)) emitLdr32(uint32_t *p, int *n, int rt, int rn);
void emitStr32(uint32_t *p, int *n, int rt, int rn);
void emitStr64(uint32_t *p, int *n, int rt, int rn);
void emitBlr(uint32_t *p, int *n, int rn);
void emitRet(uint32_t *p, int *n);
void emitPaciza(uint32_t *p, int *n, int rd);
void emitBLabel(uint32_t *p, int *n, int targetIdx);
void patchMov64(uint32_t *p, int idx, int rd, uint64_t val);
int odbgBuildFridaStub(uint32_t *code, uint64_t codeAddr, uint64_t dataAddr, uint32_t canary, uint64_t pthreadCreAddr, uint64_t dlopenAddr, uint64_t pthreadExitAddr, uint64_t dlerrorAddr, uint64_t pauseAddr, uint64_t *routineAddrOut, uint64_t *parkAddrOut);
kern_return_t remoteDlopenFrida(task_t task, odbg_image_t *imgs, int n, const char *path, NSMutableString *log, BOOL *executed);
kern_return_t remoteDlopenDirect(task_t task, odbg_image_t *imgs, int n, const char *path, NSMutableString *log, BOOL *executed);
uint64_t remoteWriteString(task_t task, const char *str, NSString **err);
kern_return_t remoteNewThread2(task_t task, uint64_t pcAddr, uint64_t lrAddr, uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3, uint64_t *stackTopOut, thread_act_t *outTh, NSString **err);
kern_return_t remoteNewThread(task_t task, uint64_t pcAddr, uint64_t lrAddr, uint64_t x0, uint64_t x1, uint64_t *stackTopOut, thread_act_t *outTh, NSString **err);
BOOL odbgParkedInPause(arm_thread_state64_t *st, uint64_t pauseAddr);
uint64_t odbgStatePC(arm_thread_state64_t *st);
kern_return_t remoteDlopenPthread(task_t task, odbg_image_t *imgs, int n, const char *path, NSMutableString *log, BOOL *executed);
kern_return_t remoteDlopenHijack(task_t task, const char *path, NSString **detail);
kern_return_t remoteDlopen(task_t task, const char *path, NSString **detail);
NSString *cmdFridaDlopen(NSString *arg);
NSString *cmdDirectDlopen(NSString *arg);
NSString *cmdCall(NSString *arg);
NSString *cmdPthreadDlopen(NSString *arg);
NSString *cmdRxTest(NSString *arg);
NSString *cmdImages(NSString *arg);
NSString *cmdRE(NSString *arg);
NSString *odbgJSONText(NSDictionary *value);
NSString *cmdReplica(NSString *arg);
NSString *cmdRescue(NSString *arg);
NSString *cmdSym(NSString *arg);
NSString *cmdExecProbe(NSString *arg);
NSString *cmdWindowProbe(NSString *arg);
NSString *cmdHijack(NSString *arg);
NSString *cmdSpawn(NSString *arg);
NSString *cmdInjectImpl(NSString *arg);
NSString *odbgRunCapture(NSString *exe, NSArray<NSString *> *args, int timeoutSec);
NSString *cmdRunCapture(NSString *arg);
NSString *cmdNotify(NSString *arg);
NSString *cmdPutBegin(NSString *arg);
NSString *cmdPutEnd(NSString *arg);
NSString *cmdGetBase64(NSString *arg);
NSString *cmdDpkgInstall(NSString *arg);
NSString *cmdRestart(void);
NSString *helpText(void);
void odbgVcDumpAppend(NSString *s);
NSString *cmdVcLog(NSString *arg);
NSString *cmdVcClear(NSString *arg);
NSString *netInfo(void);
NSString *systemInfo(void);
NSString *tailLog(NSString *arg);
BOOL odbgHasImage(pid_t pid, const char *needle);
NSString *cmdInject(NSString *arg);
BOOL odbgSafeModeActive(void);
void *autoInjectThread(void *arg);
NSString *cmdAuto(NSString *arg);
NSString *dispatchCommand(NSString *cmd);
NSString *ODDaemonHandleRPCCommand(NSString *cmd);
void *ODDaemonStatusThread(void *unused);
void *beaconThread(void *unused);
void *bonjourThread(void *unused);
NSString *loadToken(void);
void odbgLogFootprint(const char *tag);
BOOL odbgPeerIsLoopback(int fd);
void odbgWriteAll(int fd, const char *text, size_t length);
NSString *odbgCommandLogSummary(NSString *command);
void clientLoop(int fd);
void *clientThread(void *arg);
#endif
