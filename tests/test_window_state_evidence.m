#if defined(TAN_WINDOW_FOUNDATION_TEST)
#import <Foundation/Foundation.h>
#else
#import <UIKit/UIKit.h>
#endif
#import <objc/runtime.h>
#import <dlfcn.h>
#import <unistd.h>
#import <math.h>
#import <CoreFoundation/CoreFoundation.h>
#ifdef TAN_WINDOW_FIXTURE_DYLIB
static id FixtureSceneID,FixturePendingBundle;
void TWFixtureSetReceiptObjects(id sceneID,id pending) { FixtureSceneID=sceneID;FixturePendingBundle=pending; }
static BOOL BadArgumentGetter(id object,SEL selector,id extra) { abort(); }
@interface TOJBClass015 : UIWindow
@end
@implementation TOJBClass015
- (Class)class { abort(); } // 宿主身份必须走runtime，不调用此getter。
@end
@interface TWFixtureDedicatedSubclass : TOJBClass015
@end
@implementation TWFixtureDedicatedSubclass
@end
@interface TOJBClass012 : UIView
@end
@implementation TOJBClass012
- (NSString *)bundleID { NSCAssert(NSThread.isMainThread,@"main"); return @"com.example.fixture"; }
- (id)scene { return self; }
- (id)sceneID { NSCAssert(NSThread.isMainThread,@"main");return FixtureSceneID; }
- (id)pendingFullscreenLaunchBundleID { NSCAssert(NSThread.isMainThread,@"main");return FixturePendingBundle; }
- (id)pipSceneHandle { [NSException raise:@"fixture" format:@"private-reason-must-not-escape"]; return nil; }
- (id)sceneViewController { return self; }
- (id)hostView { return self; }
- (BOOL)miniWindowModeEnabled { return NO; }
- (double)reusingExistingScene { return 1.0; }
- (BOOL)shouldTerminateProcessOnClose:(id)unused { return NO; }
- (BOOL)isClosingWithKeepAliveAnimation { return NO; }
- (BOOL)skipBackgroundedUpdateOnImmediateKeepAliveClose { return NO; }
+ (void)load {
    char types[32];snprintf(types,sizeof(types),"%s24@0:8@16",@encode(BOOL));
    class_addMethod(self,NSSelectorFromString(@"didPrelaunchFullscreenDuringHandoff"),(IMP)BadArgumentGetter,types);
}
- (double)visualScale { return NAN; }
@end
id TWFixtureWrongBundle(id object,SEL selector) { return @42; }
static NSUInteger FixtureActionCount,FixtureActionMode;
NSUInteger TWFixtureActionCount(void) { return FixtureActionCount; }
void TWFixtureActionMode(NSUInteger mode) { FixtureActionMode=mode; }
@interface TOJBBarGestureBridge : NSObject
+ (void)toggleMultiScreenMode;
@end
@implementation TOJBBarGestureBridge
+ (void)toggleMultiScreenMode {
    NSCAssert(NSThread.isMainThread,@"action must be main");FixtureActionCount++;
    if(FixtureActionMode==1)[NSException raise:@"action" format:@"private-action-reason"];
    if(FixtureActionMode==2)usleep(30000);
}
@end
@interface TWFixtureBadABIBridge : NSObject
@end
@implementation TWFixtureBadABIBridge
+ (double)toggleMultiScreenMode { abort(); }
@end
@interface TWFixtureBadArgumentBridge : NSObject
@end
@implementation TWFixtureBadArgumentBridge
+ (void)load { class_addMethod(object_getClass(self),NSSelectorFromString(@"toggleMultiScreenMode"),(IMP)BadArgumentGetter,"v24@0:8@16"); }
@end

#elif defined(TAN_WINDOW_FOUNDATION_TEST)
#import "../src/plugin/TANWindowStateEvidence.m"
int main(void) { @autoreleasepool {
    NSString *receipt=TANWindowStateReceipt(@"tojb");
    NSDictionary *d=[NSJSONSerialization JSONObjectWithData:[receipt dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    if(![d[@"status"] isEqual:@"unavailable"] || ![d[@"format"] isEqual:@"odebug-window-state-v1"] || !d[@"budgets"] || !d[@"samples"] || ![d[@"scope"] isEqual:@"attached-original-hosts-v1"])return 1;
    NSString *value=TANEvidenceCaptureOnMain(^NSString *(BOOL (^cancel)(void)){(void)cancel;return NSThread.isMainThread ? @"main" : @"wrong";},.1);
    if(![value isEqual:@"main"])return 2;
    NSDictionary *a=[NSJSONSerialization JSONObjectWithData:[TANWindowActionReceipt(@"tojb toggle-multiscreen") dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    if(![a[@"status"] isEqual:@"unavailable"] || [a[@"actionMayHaveRun"] boolValue])return 3;
    puts("PASS: Foundation-only unavailable receipt and shared executor");
 }return 0; }
#else
#define TAN_WINDOW_STATE_TESTING 1
#import "../src/plugin/TANWindowStateEvidence.m"
static NSUInteger reads;
static id WrongOwner(id object,SEL selector) { return @"untrusted"; }
static void MainRead(void) { NSCAssert(NSThread.isMainThread,@"main UIKit getter"); reads++; }

@implementation UIView
- (NSArray *)subviews { MainRead(); return _subviews ?: @[]; }
- (CGRect)frame { MainRead();return _frame; }
- (CGRect)bounds { MainRead();return _bounds; }
- (CGPoint)center { MainRead();return _center; }
- (CGAffineTransform)transform { MainRead();return _transform; }
- (BOOL)isHidden { MainRead();return _hidden; }
- (BOOL)isUserInteractionEnabled { MainRead();return _userInteractionEnabled; }
- (CGFloat)alpha { MainRead();return _alpha; }
- (UIView *)superview { MainRead();return _superview; }
- (id)window { MainRead();return _window; }

- (id)layer { [NSException raise:@"forbidden" format:@"no CA"]; return nil; }
- (NSString *)description { [NSException raise:@"forbidden" format:@"no description"];return nil; }
- (id)valueForKey:(NSString *)key { [NSException raise:@"forbidden" format:@"no KVC"]; return nil; }
@end
@implementation UIWindow
@end
@interface SBRootSceneWindow : UIWindow
@end
@implementation SBRootSceneWindow
@end
@interface TWFixtureRootSubclass : SBRootSceneWindow
@end
@implementation TWFixtureRootSubclass
@end
@interface TWNoReadView : UIView
@end
@implementation TWNoReadView
- (NSArray *)subviews { [NSException raise:@"forbidden" format:@"out-of-scope subtree read"];return nil; }
@end
@implementation UIWindowScene
@end
@implementation UIApplication
+ (instancetype)sharedApplication { static id app; if(!app)app=[self new]; NSCAssert(NSThread.isMainThread,@"main"); return app; }
@end
static void Require(BOOL ok,const char *why) { if(!ok){fprintf(stderr,"FAIL: %s\n",why);exit(1);} }
static NSDictionary *Action(NSString *s) { return [NSJSONSerialization JSONObjectWithData:[TANWindowActionReceipt(s) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]; }
static NSDictionary *Receipt(NSString *s) {
 NSData *d=[TANWindowStateReceipt(s) dataUsingEncoding:NSUTF8StringEncoding];
 NSDictionary *r=[NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
 for(NSDictionary *w in r[@"windows"])Require(CFGetTypeID((__bridge CFTypeRef)w[@"present"])==CFBooleanGetTypeID(),"window presence must encode JSON boolean");
 for(NSDictionary *v in r[@"samples"])for(NSString *key in @[@"sceneID",@"pendingFullscreenLaunchBundleID"]){
  NSDictionary *g=v[@"getters"][key];if(![g[@"status"] isEqual:@"ok"])continue;
  Require(CFGetTypeID((__bridge CFTypeRef)g[@"value"][@"present"])==CFBooleanGetTypeID(),"identifier presence must encode JSON boolean");
 }
 return r;
}
int main(int argc,char **argv) { @autoreleasepool {
 Require(argc==2,"fixture path");
 Require(dlopen(argv[1],RTLD_NOW|RTLD_GLOBAL)!=NULL,"load fixture");
 UIApplication *app=UIApplication.sharedApplication;
 UIWindow *w=[NSClassFromString(@"TWFixtureDedicatedSubclass") new]; UIView *v=[NSClassFromString(@"TOJBClass012") new];
 w.subviews=@[v];v.superview=w;v.window=w;
 UIWindowScene *scene=[UIWindowScene new];scene.windows=@[w];app.connectedScenes=[NSSet setWithObject:scene];app.windows=@[w];
 NSDictionary *r=Receipt(@"arbitrary");Require([r[@"status"] isEqual:@"invalidProfile"],"fixed profile only");
 r=Receipt(@"tojb");Require(![r[@"status"] isEqual:@"ok"],"production UUID rejects host fixture");
 // 测试pin仅在编译宏下存在；镜像/IMP仍由真实dladdr/dyld验证。
 NSDictionary *image=nil;
 for(uint32_t i=0;i<_dyld_image_count();i++) {
   const char *n=_dyld_get_image_name(i);
   if(n && [[NSString stringWithUTF8String:n].lastPathComponent isEqual:@"TrollOpenJB.dylib"])
     image=TWImage(_dyld_get_image_header(i));
 }
 Require(image!=nil,"bounded loaded UUID parser");
 Require(TWPinned(@{@"cpuType":@(CPU_TYPE_ARM64),@"cpuSubtype":@0,@"uuid":@"f9b69109-8b2b-39f9-88cc-1a3d43c1962f"}),"arm64 original UUID pin");
 Require(TWPinned(@{@"cpuType":@(CPU_TYPE_ARM64),@"cpuSubtype":@2,@"uuid":@"2792c192-3023-3fe1-b18f-277eb960b1b6"}),"arm64e original UUID pin");
 Require(!TWPinned(@{@"cpuType":@(CPU_TYPE_ARM64),@"cpuSubtype":@0,@"uuid":@"2792c192-3023-3fe1-b18f-277eb960b1b6"}),"UUID/architecture binding");
 struct {struct mach_header_64 header;struct uuid_command uuid;} malformed={0};
 malformed.header.magic=MH_MAGIC_64;malformed.header.ncmds=1;malformed.header.sizeofcmds=sizeof(malformed.uuid);
 malformed.uuid.cmd=LC_UUID;malformed.uuid.cmdsize=UINT32_MAX;
 Require(TWImage((const void *)&malformed)==nil,"oversized load command rejected");
 malformed.header.sizeofcmds=UINT32_MAX;
 Require(TWImage((const void *)&malformed)==nil,"oversized load command table rejected before read");
 TWTestUUID=image[@"uuid"];
 r=Receipt(@"tojb");
 Require([r[@"status"] isEqual:@"partial"],"pinned fixture with field errors is partial");
 Require([r[@"counts"][@"windows"] unsignedIntegerValue]==1,"scene/app windows deduplicated");
 Require([r[@"scope"] isEqual:@"attached-original-hosts-v1"] && [r[@"counts"][@"enumeratedWindows"] unsignedIntegerValue]==1,"fixed host scope with bounded enumeration count");

 Require([r[@"counts"][@"samples"] unsignedIntegerValue]==1,"tree fixture sampled once");
 NSDictionary *getters=[r[@"samples"] firstObject][@"getters"];
 Require([getters[@"bundleID"][@"value"] isEqual:@"com.example.fixture"],"typed object getter");
 Require([getters[@"miniWindowModeEnabled"][@"status"] isEqual:@"ok"],"typed BOOL getter");
 Require([getters[@"reusingExistingScene"][@"status"] isEqual:@"typeMismatch"],"wrong return ABI rejected");
 Require([getters[@"shouldTerminateProcessOnClose"][@"status"] isEqual:@"missing"],"getter with argument not invoked");
 Require([getters[@"pipSceneHandle"][@"status"] isEqual:@"exception"],"per-field exception");
 Require([getters[@"didPrelaunchFullscreenDuringHandoff"][@"status"] isEqual:@"typeMismatch"],"extra Method argument rejected before call");
 Require([getters[@"visualScale"][@"status"] isEqual:@"nonFinite"],"non-finite custom result");
 Require(![TANWindowStateReceipt(@"tojb") containsString:@"private-reason"],"exception reason not disclosed");
 // 两个关窗标识仅允许分类，不输出字符串内容或对象身份。
 void (*setReceiptObjects)(id,id)=(void (*)(id,id))dlsym(RTLD_DEFAULT,"TWFixtureSetReceiptObjects");
 Require(setReceiptObjects!=NULL,"classification fixture seam");
 for(NSDictionary *test in @[
   @{@"scene":NSNull.null,@"pending":NSNull.null,@"present":@NO,@"translation":@NO},
   @{@"scene":@"private-scene-identifier",@"pending":@"com.charlieleung.trollopenjb.fullscreen.translation",@"present":@YES,@"translation":@YES},
   @{@"scene":@"private-scene-identifier",@"pending":@"private.application.bundle",@"present":@YES,@"translation":@NO},
   @{@"scene":@"",@"pending":@"",@"present":@YES,@"translation":@NO}]) {
   setReceiptObjects(test[@"scene"]==NSNull.null ? nil:test[@"scene"],test[@"pending"]==NSNull.null ? nil:test[@"pending"]);
   r=Receipt(@"tojb");NSDictionary *g=r[@"samples"][0][@"getters"];
   Require([g[@"sceneID"][@"status"] isEqual:@"ok"] && [g[@"sceneID"][@"argumentCount"] isEqual:@2],"sceneID exact object ABI");
   Require([g[@"sceneID"][@"value"] isEqual:@{@"present":test[@"present"]}],"sceneID presence only");
   Require([g[@"pendingFullscreenLaunchBundleID"][@"value"] isEqual:@{@"present":test[@"present"],@"translation":test[@"translation"]}],"nil/translation/application classification");
   NSString *encoded=TWJSON(@[g[@"sceneID"],g[@"pendingFullscreenLaunchBundleID"]]);
   Require(![encoded containsString:@"private-scene-identifier"] && ![encoded containsString:@"private.application.bundle"] && ![encoded containsString:@"com.charlieleung.trollopenjb.fullscreen.translation"],"no raw classification values");
 }
 setReceiptObjects(@42,@42);r=Receipt(@"tojb");
 for(NSString *name in @[@"sceneID",@"pendingFullscreenLaunchBundleID"]) {
   NSDictionary *field=r[@"samples"][0][@"getters"][name];
   Require([field[@"status"] isEqual:@"typeMismatch"] && !field[@"value"],"non-NSString classification rejected");
   Method m=class_getInstanceMethod(NSClassFromString(@"TOJBClass012"),NSSelectorFromString(name));
   IMP saved=method_setImplementation(m,(IMP)WrongOwner);r=Receipt(@"tojb");
   Require([r[@"samples"][0][@"getters"][name][@"status"] isEqual:@"ownerMismatch"],"classification foreign IMP rejected");
   method_setImplementation(m,saved);
 }
 setReceiptObjects(nil,nil);
 Method bundle=class_getInstanceMethod(NSClassFromString(@"TOJBClass012"),@selector(bundleID));
 IMP old=method_setImplementation(bundle,(IMP)WrongOwner);
 r=Receipt(@"tojb");Require([r[@"samples"][0][@"getters"][@"bundleID"][@"status"] isEqual:@"ownerMismatch"],"foreign IMP rejected");
 IMP bad=(IMP)dlsym(RTLD_DEFAULT,"TWFixtureWrongBundle");Require(bad!=NULL,"fixture wrong object IMP");
 method_setImplementation(bundle,bad);r=Receipt(@"tojb");
 Require([r[@"samples"][0][@"getters"][@"bundleID"][@"status"] isEqual:@"typeMismatch"],"non-string bundle rejected");
 method_setImplementation(bundle,old);
 NSString *pin=TWTestUUID;TWTestUUID=@"wrong";NSUInteger before=reads;
 r=Receipt(@"tojb");Require([r[@"status"] isEqual:@"imageMismatch"] && before==reads,"UUID mismatch precedes UI reads");TWTestUUID=pin;
 // 同名类但类镜像不同，不能以名称猜原件。
 Class fake=objc_allocateClassPair(NSClassFromString(@"TOJBClass012"),"TOJBClassFake",0);objc_registerClassPair(fake);
 Require(!TWClassOwner(fake,image),"class owner gate rejects runtime class");
 w.subviews=@[[fake new]];r=Receipt(@"tojb");
 Require([r[@"samples"][0][@"status"] isEqual:@"ownerMismatch"],"foreign subclass is not sampled");
 w.subviews=@[v];
 v.frame=CGRectMake(NAN,0,1,1);r=Receipt(@"tojb");
 Require([r[@"samples"][0][@"fields"][@"frame"][@"status"] isEqual:@"nonFinite"],"non-finite UIKit JSON safe");
 v.frame=CGRectZero;
 // 环/重复引用不能多采，也不能无限遍历。
 v.subviews=@[w,v];r=Receipt(@"tojb");Require([r[@"counts"][@"nodes"] unsignedIntegerValue]==2,"sampled floating view terminates traversal");v.subviews=@[];
 NSMutableArray *wide=[NSMutableArray array];for(NSUInteger i=0;i<5000;i++)[wide addObject:[UIView new]];
 w.subviews=wide;r=Receipt(@"tojb");Require([r[@"truncated"] boolValue] && [r[@"counts"][@"nodes"] unsignedIntegerValue]<=4096,"node budget");
 UIView *root=[UIView new],*leaf=root;for(NSUInteger i=0;i<20;i++){UIView *next=[UIView new];leaf.subviews=@[next];leaf=next;}
 w.subviews=@[root];r=Receipt(@"tojb");Require([r[@"truncated"] boolValue] && [r[@"counts"][@"nodes"] unsignedIntegerValue]==17,"depth budget");
 NSMutableArray *many=[NSMutableArray array];for(NSUInteger i=0;i<70;i++)[many addObject:[NSClassFromString(@"TOJBClass015") new]];
 scene.windows=many;app.windows=many;r=Receipt(@"tojb");Require([r[@"counts"][@"windows"] unsignedIntegerValue]==64 && [r[@"counts"][@"enumeratedWindows"] unsignedIntegerValue]==64 && [r[@"truncated"] boolValue],"window budget");
 scene.windows=@[w];app.windows=@[w];w.subviews=@[v];
 // 不扫描普通系统窗口；Dedicated可嵌套，但采样Class012后不进入scene树。
 UIView *container=[UIView new];container.subviews=@[v];w.subviews=@[container];
 v.subviews=@[[TWNoReadView new]];
 UIWindow *unrelated=[UIWindow new];UIView *systemDeep=[UIView new],*systemLeaf=systemDeep;
 for(NSUInteger i=0;i<32;i++){UIView *next=[UIView new];systemLeaf.subviews=@[next];systemLeaf=next;}
 unrelated.subviews=@[systemDeep];scene.windows=@[unrelated,w];app.windows=@[w,unrelated];
 r=Receipt(@"tojb");
 Require(![r[@"truncated"] boolValue] && [r[@"counts"][@"samples"] unsignedIntegerValue]==1 && [r[@"counts"][@"windows"] unsignedIntegerValue]==1 && [r[@"counts"][@"enumeratedWindows"] unsignedIntegerValue]==2,"unrelated system deep trees ignored, Dedicated nesting sampled");
 Require([r[@"counts"][@"nodes"] unsignedIntegerValue]==3 && [r[@"errors"] count]==0,"never descend below sampled window");
 // Root只检查直接子节点；系统sceneContainer和浮窗scene子树都不得进入。
 UIWindow *rootHost=[TWFixtureRootSubclass new];UIView *rootFloat=[NSClassFromString(@"TOJBClass012") new];
 rootFloat.subviews=@[[TWNoReadView new]];
 rootHost.subviews=@[[TWNoReadView new],rootFloat];scene.windows=@[rootHost,unrelated];app.windows=@[rootHost,unrelated];
 r=Receipt(@"tojb");
 Require([r[@"counts"][@"samples"] unsignedIntegerValue]==1 && [r[@"counts"][@"nodes"] unsignedIntegerValue]==3 && ![r[@"truncated"] boolValue] && [r[@"errors"] count]==0,"Root direct float captured without system subtree reads");
 scene.windows=@[rootHost,w,unrelated];app.windows=@[w,rootHost,unrelated];r=Receipt(@"tojb");
 Require([r[@"counts"][@"samples"] unsignedIntegerValue]==2 && [r[@"counts"][@"windows"] unsignedIntegerValue]==2 && [r[@"counts"][@"enumeratedWindows"] unsignedIntegerValue]==3 && ![r[@"truncated"] boolValue],"Dedicated and Root selected together, system window excluded");
 scene.windows=@[rootHost,unrelated];app.windows=@[rootHost,unrelated];
 rootHost.subviews=@[[TWNoReadView new]];r=Receipt(@"tojb");
 Require([r[@"status"] isEqual:@"ok"] && [r[@"counts"][@"samples"] unsignedIntegerValue]==0,"selected Root can truthfully have no floating windows");
 scene.windows=@[unrelated];app.windows=@[unrelated];r=Receipt(@"tojb");
 Require([r[@"status"] isEqual:@"partial"] && [r[@"error"] isEqual:@"hostRootsMissing"] && [r[@"counts"][@"windows"] unsignedIntegerValue]==0,"no selected hosts cannot report complete empty");
 scene.windows=@[w];app.windows=@[w];w.subviews=@[v];v.subviews=@[];
 // 真正后台调用，主线程runloop执行collector，所有stub getter均断言main。
 __block BOOL done=NO;__block NSDictionary *background;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
   NSDictionary *value=Receipt(@"tojb");dispatch_async(dispatch_get_main_queue(),^{background=value;done=YES;});
 });
 NSTimeInterval stop=NSProcessInfo.processInfo.systemUptime+3;
 while(!done && NSProcessInfo.processInfo.systemUptime<stop)CFRunLoopRunInMode(kCFRunLoopDefaultMode,.01,false);
 Require(done && [background[@"status"] isEqual:@"partial"] && [background[@"mainThread"] boolValue],"background capture actually executes on main");
 Require([TANEvidenceCaptureOnMain(^NSString *(BOOL (^cancel)(void)){Require(NSThread.isMainThread,"inline main");return @"inline";},.1) isEqual:@"inline"],"main never self-waits");
 NSString *error=TANEvidenceCaptureOnMain(^NSString *(BOOL (^cancel)(void)){[NSException raise:@"bad" format:@"secret"];return nil;},.1);
 Require([error containsString:@"captureException"] && ![error containsString:@"secret"],"executor sanitizes exception");
 // 主线程暂不drain，确保超时任务仍排队；之后drain不得进入capture。
 __block NSUInteger entered=0;__block NSString *timed;
 dispatch_semaphore_t completed=dispatch_semaphore_create(0);
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
   timed=TANEvidenceCaptureOnMain(^NSString *(BOOL (^cancel)(void)){entered++;return @"wrong";},.03);
   dispatch_semaphore_signal(completed);
 });
 Require(dispatch_semaphore_wait(completed,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,"finite timeout while main busy");
 Require([timed containsString:@"timeout"],"timeout status");
 for(NSUInteger i=0;i<5;i++)CFRunLoopRunInMode(kCFRunLoopDefaultMode,.01,false);
 Require(entered==0,"queued cancellation performs no UI capture");
 // Collector自身使用相同执行器，取消后不得读树。
 TWTestTimeout=.03;before=reads;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{ timed=TANWindowStateReceipt(@"tojb");dispatch_semaphore_signal(completed); });
 Require(dispatch_semaphore_wait(completed,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,"collector finite timeout");
 for(NSUInteger i=0;i<5;i++)CFRunLoopRunInMode(kCFRunLoopDefaultMode,.01,false);
 Require([timed containsString:@"timeout"] && reads==before,"cancelled queued collector reads no UIKit");TWTestTimeout=1;
 // 已在执行的capture通过cancel闭包感知deadline，不由worker调用UIKit。
 NSString *cooperative=TANEvidenceCaptureOnMain(^NSString *(BOOL (^cancel)(void)){usleep(30000);Require(cancel(),"cooperative deadline");return @"late";},.01);
 Require([cooperative containsString:@"timeout"],"deadline result not success");
 // 受限动作必须与只读snapshot分离，fixture真实classmethod只计次不做业务。
 NSUInteger (*actionCount)(void)=(NSUInteger (*)(void))dlsym(RTLD_DEFAULT,"TWFixtureActionCount");
 void (*actionMode)(NSUInteger)=(void (*)(NSUInteger))dlsym(RTLD_DEFAULT,"TWFixtureActionMode");
 Require(actionCount && actionMode,"action fixture exports");
 for(NSString *invalid in @[@"tojb",@"toggle-multiscreen",@"tojb toggle-multiscreen ",@"tojb arbitrary",@"TOJB toggle-multiscreen"])
   Require([Action(invalid)[@"status"] isEqual:@"invalidAction"],"reject all nonexact actions");
 Require(actionCount()==0,"invalid actions have zero effects");
 // macOS fixture仅投影动作架构；固定RVA/指令豁免仍需显式测试UUID。
 TWTestActionArchitecture=@{@"cpuType":@(CPU_TYPE_ARM64),@"cpuSubtype":@2};
 NSDictionary *action=Action(@"tojb toggle-multiscreen");
 Require([action[@"status"] isEqual:@"invoked"] && [action[@"mainThread"] boolValue] && actionCount()==1,"fixed action invokes once on main");
 Require([action[@"format"] isEqual:@"odebug-window-action-v1"] && [action[@"action"] isEqual:@"toggle-multiscreen"] && action[@"method"][@"rva"],"action receipt metadata");
 // 实际冻结入口只做有界字节比较，不执行该缓冲区。
 NSString *savedTestPin=TWTestUUID;TWTestUUID=nil;
 unsigned char prefix[12]={0xa0,0x06,0x00,0xf0,0x00,0xc0,0x27,0x91,0xd7,0x74,0xff,0x17};
 NSMutableData *entryBytes=[NSMutableData dataWithBytes:prefix length:sizeof(prefix)];
 uintptr_t entry=(uintptr_t)entryBytes.bytes;
 NSDictionary *entryImage=@{@"cpuType":@(CPU_TYPE_ARM64),@"cpuSubtype":@2,@"base":@(entry-0x5E2C4)};
 Require(TWActionEntryCheck(entryImage,(const void *)entry)==nil,"frozen 12-byte entry admitted without execution");
 ((unsigned char *)entryBytes.mutableBytes)[11]^=1;
 Require([TWActionEntryCheck(entryImage,(const void *)entry) isEqual:@"entryMismatch"],"inline entry change rejected");
 Require([TWActionEntryCheck(entryImage,(const void *)(entry+4)) isEqual:@"entryMismatch"],"selector exchanged to different RVA rejected");
 NSMutableDictionary *wrongArchitecture=[entryImage mutableCopy];wrongArchitecture[@"cpuSubtype"]=@0;
 Require([TWActionEntryCheck(wrongArchitecture,(const void *)entry) isEqual:@"unsupportedArchitecture"],"arm64 action rejected");
 wrongArchitecture[@"cpuType"]=@0;wrongArchitecture[@"cpuSubtype"]=@2;
 Require([TWActionEntryCheck(wrongArchitecture,(const void *)entry) isEqual:@"unsupportedArchitecture"],"CPU type checked independently");
 TWTestUUID=savedTestPin;
 NSUInteger actionBefore=actionCount();
 (void)Receipt(@"tojb");Require(actionCount()==actionBefore,"snapshot has no action side effects");
 TWTestActionArchitecture=@{@"cpuType":@(CPU_TYPE_ARM64),@"cpuSubtype":@0};action=Action(@"tojb toggle-multiscreen");
 Require([action[@"status"] isEqual:@"unsupportedArchitecture"] && ![action[@"actionMayHaveRun"] boolValue] && actionCount()==actionBefore,"wrong action architecture zero effects");
 TWTestActionArchitecture=@{@"cpuType":@(CPU_TYPE_ARM64),@"cpuSubtype":@2};

 TWTestUUID=@"unapproved";action=Action(@"tojb toggle-multiscreen");TWTestUUID=pin;
 Require([action[@"status"] isEqual:@"imageMismatch"] && actionCount()==actionBefore,"action UUID refusal zero effects");
 for(NSString *badClass in @[@"TWFixtureBadABIBridge",@"TWFixtureBadArgumentBridge"]) {
   TWTestActionBridge=NSClassFromString(badClass);action=Action(@"tojb toggle-multiscreen");
   Require([action[@"status"] isEqual:@"typeMismatch"] && ![action[@"actionMayHaveRun"] boolValue] && actionCount()==actionBefore,"class method wrong ABI refuses zero effects");
 }
 TWTestActionBridge=fake;action=Action(@"tojb toggle-multiscreen");
 Require([action[@"status"] isEqual:@"ownerMismatch"] && actionCount()==actionBefore,"action class owner refusal");
 TWTestActionBridge=Nil;
 Method toggle=class_getClassMethod(NSClassFromString(@"TOJBBarGestureBridge"),NSSelectorFromString(@"toggleMultiScreenMode"));
 IMP savedToggle=method_setImplementation(toggle,(IMP)WrongOwner);action=Action(@"tojb toggle-multiscreen");
 Require([action[@"status"] isEqual:@"ownerMismatch"] && actionCount()==actionBefore,"action foreign IMP refusal zero effects");
 method_setImplementation(toggle,savedToggle);
 __block NSDictionary *backgroundAction;done=NO;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
   NSDictionary *value=Action(@"tojb toggle-multiscreen");dispatch_async(dispatch_get_main_queue(),^{backgroundAction=value;done=YES;});
 });
 stop=NSProcessInfo.processInfo.systemUptime+3;
 while(!done && NSProcessInfo.processInfo.systemUptime<stop)CFRunLoopRunInMode(kCFRunLoopDefaultMode,.01,false);
 Require(done && [backgroundAction[@"status"] isEqual:@"invoked"] && [backgroundAction[@"mainThread"] boolValue] && actionCount()==actionBefore+1,"background action invokes exactly once on main");
 actionBefore=actionCount();TWTestTimeout=.03;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{timed=TANWindowActionReceipt(@"tojb toggle-multiscreen");dispatch_semaphore_signal(completed);});
 Require(dispatch_semaphore_wait(completed,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,"action bounded queue timeout");
 NSDictionary *queued=[NSJSONSerialization JSONObjectWithData:[timed dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
 Require([queued[@"status"] isEqual:@"timeout"] && ![queued[@"actionMayHaveRun"] boolValue],"queued timeout known uninvoked");
 for(NSUInteger i=0;i<5;i++)CFRunLoopRunInMode(kCFRunLoopDefaultMode,.01,false);
 Require(actionCount()==actionBefore,"cancelled queued action zero effects after drain");TWTestTimeout=1;
 actionMode(1);action=Action(@"tojb toggle-multiscreen");
 Require([action[@"status"] isEqual:@"unknown"] && [action[@"actionMayHaveRun"] boolValue] && actionCount()==actionBefore+1,"throwing invoked action is unknown, never retry-safe");
 Require(![TWJSON(action) containsString:@"private-action-reason"],"action exception reason hidden");
 actionBefore=actionCount();actionMode(2);TWTestTimeout=.01;action=Action(@"tojb toggle-multiscreen");
 Require([action[@"status"] isEqual:@"unknown"] && [action[@"actionMayHaveRun"] boolValue] && [action[@"cause"] isEqual:@"timeout"] && actionCount()==actionBefore+1,"post-entry timeout unknown");
 TWTestTimeout=1;actionMode(0);
 puts("PASS: fixed action identity/ABI/owner/main/queued-cancel/unknown safeguards");

 puts("PASS: window-state identity/ABI/budgets/main-thread/queued-cancel behavior");
 }return 0; }
#endif
