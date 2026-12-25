#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <sys/time.h>
#import <sys/utsname.h>
#import <sys/stat.h>
#import <sys/mman.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>
#import <string.h>
#import "TANDebugConsole.h"
#import "TANDebugVCDump.h"
#import "TANHookConsole.h"
#import "TANReconIndex.h"
#import "TANReverseEvidence.h"
#import "TANWindowStateEvidence.h"
#import "TANSafeMode.h"
#import "ODHIDManager.h"
#import "ODScreenManager.h"
#import "ODChannel.h"

// 内部共享接口：仅供 ODConsole*.m 与 TANDebugConsole.m 使用。
extern NSString *tan_lastCmd;
extern NSMutableString *tan_lastCommandOutput;
extern BOOL tan_captureCommandOutput;
extern BOOL tan_lastCommandOutputTruncated;
extern const NSUInteger tan_lastCommandOutputLimit;

NSString *tan_clr(NSString *color, NSString *msg);
BOOL tan_isReadableAddress(const void *ptr);
BOOL tan_isMappedRange(const void *ptr, size_t len);
BOOL tan_isSystemFrameworkClass(Class cls);
NSString *tan_frontmostBundleId(void);
NSString *tan_classDumpString(Class cls);
NSString *tan_notifyCommand(NSString *raw);
void tan_sendRsp(int fd, NSString *msg);
void tan_resetGrepCache(void);
NSString *tan_debugToken(void);
NSString *tan_authParse(NSString *raw);
NSString *tan_helpText(void);
NSString *ODPluginHandleRPCCommand(NSString *cmd);
BOOL ODPluginForwardCanonicalCommand(int fd, NSString *raw);

BOOL tan_cmd_open(int fd, NSString *raw);
BOOL tan_cmd_screen(int fd, NSString *raw);
BOOL tan_cmd_shot(int fd, NSString *raw);
BOOL tan_cmd_hid(int fd, NSString *raw);
BOOL tan_cmd_touch(int fd, NSString *raw);
BOOL tan_cmd_text(int fd, NSString *raw);
BOOL tan_cmd_key(int fd, NSString *raw);
BOOL tan_cmd_notify(int fd, NSString *raw);
BOOL tan_cmd_mem(int fd, NSString *raw);
BOOL tan_cmd_vc(int fd, NSString *raw);
BOOL tan_cmd_front(int fd, NSString *raw);
BOOL tan_cmd_vcapp(int fd, NSString *raw);
BOOL tan_cmd_icons(int fd, NSString *raw);
BOOL tan_cmd_class(int fd, NSString *raw);
BOOL tan_cmd_inheritance(int fd, NSString *raw);
BOOL tan_cmd_ivars(int fd, NSString *raw);
BOOL tan_cmd_process(int fd, NSString *raw);
BOOL tan_cmd_apps(int fd, NSString *raw);
BOOL tan_cmd_bundle(int fd, NSString *raw);
BOOL tan_cmd_icon(int fd, NSString *raw);
BOOL tan_cmd_dump(int fd, NSString *raw);
BOOL tan_cmd_eval(int fd, NSString *raw);
BOOL tan_cmd_shorthand(int fd, NSString *raw);

// ANSI 颜色（iTerm2/终端显示；非终端会显示转义码）
#define CLR_RED     @"\033[31m"
#define CLR_GREEN   @"\033[32m"
#define CLR_YELLOW  @"\033[33m"
#define CLR_BLUE    @"\033[34m"
#define CLR_CYAN    @"\033[36m"
#define CLR_RESET   @"\033[0m"
