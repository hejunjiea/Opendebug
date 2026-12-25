#import "TANWindowStateEvidence.h"
#if __has_include(<UIKit/UIKit.h>)
#import <UIKit/UIKit.h>
#define TW_HAS_UIKIT 1
#else
#define TW_HAS_UIKIT 0
#endif
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <math.h>
#import <unistd.h>
#import <string.h>
#if __has_feature(ptrauth_calls)
#import <ptrauth.h>
#endif

static NSString *TWJSON(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                : @"{\"status\":\"serializationError\"}";
}
static NSString *TWError(NSString *status) { return TWJSON(@{@"status":status}); }
@interface TANWindowStateCaptureJob : NSObject
@property BOOL cancelled;
@property(nonatomic,strong) NSString *result;
@property(nonatomic,strong) dispatch_semaphore_t done;
@end
@implementation TANWindowStateCaptureJob
@end

NSString *TANEvidenceCaptureOnMain(NSString *(^capture)(BOOL (^)(void)), NSTimeInterval timeout) {
    if (!capture) return TWError(@"invalidCapture");
    NSTimeInterval bound = isfinite(timeout) && timeout > 0 ? fmin(timeout,5.0) : 1.0;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + bound;
    TANWindowStateCaptureJob *job = [TANWindowStateCaptureJob new];
    job.done = dispatch_semaphore_create(0);
    BOOL (^cancelled)(void) = ^BOOL{
        @synchronized(job) {
            return job.cancelled || NSProcessInfo.processInfo.systemUptime >= deadline;
        }
    };
    dispatch_block_t work = ^{
        // 超时且仍排队的任务绝不进入capture，避免任何UIKit读取。
        if (cancelled()) { dispatch_semaphore_signal(job.done); return; }
        NSString *result;
        @try { result = capture(cancelled); }
        @catch (__unused NSException *exception) { result = TWError(@"captureException"); }
        @synchronized(job) {
            if (!job.cancelled) job.result = result ?: TWError(@"emptyCapture");
        }
        dispatch_semaphore_signal(job.done);
    };
    if (NSThread.isMainThread) {
        work(); // 不等待自身；执行中的getter不可强行抢占，deadline为合作取消。
    } else {
        dispatch_async(dispatch_get_main_queue(), work);
        dispatch_semaphore_wait(job.done, dispatch_time(DISPATCH_TIME_NOW,(int64_t)(bound*NSEC_PER_SEC)));
    }
    @synchronized(job) {
        if (!job.result || NSProcessInfo.processInfo.systemUptime >= deadline) {
            job.cancelled = YES;
            return TWError(@"timeout");
        }
        return job.result;
    }
}

static const NSUInteger TWMaxNodes=4096,TWMaxWindows=64,TWMaxDepth=16;
static NSMutableDictionary *TWBase(NSString *status) {
    return [@{@"format":@"odebug-window-state-v1",@"profile":@"tojb",@"scope":@"attached-original-hosts-v1",@"PID":@(getpid()),
        @"mainThread":@(NSThread.isMainThread),@"status":status,
        @"budgets":@{@"depth":@(TWMaxDepth),@"nodes":@(TWMaxNodes),@"windows":@(TWMaxWindows)},
        @"counts":@{@"nodes":@0,@"windows":@0,@"enumeratedWindows":@0,@"samples":@0},@"truncated":@NO,
        @"originalImage":@{},@"windows":@[],@"samples":@[],@"errors":@[]} mutableCopy];
}
#if TW_HAS_UIKIT
#ifdef TAN_WINDOW_STATE_TESTING
static NSString *TWTestUUID;
static NSTimeInterval TWTestTimeout = 1.0;
static Class TWTestActionBridge;
static NSDictionary *TWTestActionArchitecture;
#endif
static NSString *TWIdentity(id object) {
    return object ? [NSString stringWithFormat:@"%p",(__bridge void *)object] : @"nil";
}
static NSString *TWClass(id object) {
    const char *name=object ? class_getName(object_getClass(object)) : NULL;
    return name ? [NSString stringWithUTF8String:name] : @"nil";
}
static NSDictionary *TWObject(id object) {
    return @{@"present":@((BOOL)(object!=nil)),@"identity":TWIdentity(object),@"class":TWClass(object)};
}
// 只读dyld的有界header/commands，或已核Method入口固定12字节；不接受外部地址。
static BOOL TWReadHeaderBytes(uintptr_t address,void *out,size_t length) {
    vm_size_t actual=0;
    return vm_read_overwrite(mach_task_self(),(vm_address_t)address,(vm_size_t)length,(vm_address_t)out,&actual)==KERN_SUCCESS && actual==length;
}
static NSDictionary *TWImage(const struct mach_header *loaded) {
    struct mach_header_64 header;
    if (!loaded || !TWReadHeaderBytes((uintptr_t)loaded,&header,sizeof(header)) || header.magic!=MH_MAGIC_64 ||
        header.ncmds==0 || header.ncmds>4096 || header.sizeofcmds>1024*1024 ||
        header.sizeofcmds<sizeof(struct load_command) || UINTPTR_MAX-(uintptr_t)loaded<sizeof(header)+header.sizeofcmds) return nil;
    NSMutableData *commands=[NSMutableData dataWithLength:header.sizeofcmds];
    if(!TWReadHeaderBytes((uintptr_t)loaded+sizeof(header),commands.mutableBytes,commands.length))return nil;
    NSString *uuid=nil; size_t offset=0;
    for(uint32_t i=0;i<header.ncmds;i++) {
        if(commands.length-offset<sizeof(struct load_command))return nil;
        struct load_command lc;memcpy(&lc,(const char *)commands.bytes+offset,sizeof(lc));
        if(lc.cmdsize<sizeof(lc) || lc.cmdsize>commands.length-offset)return nil;
        if(lc.cmd==LC_UUID) {
            if(uuid || lc.cmdsize!=sizeof(struct uuid_command))return nil;
            struct uuid_command u;memcpy(&u,(const char *)commands.bytes+offset,sizeof(u));
            uuid=[[[NSUUID alloc] initWithUUIDBytes:u.uuid].UUIDString lowercaseString];
        }
        offset+=lc.cmdsize;
    }
    if(offset!=commands.length || !uuid)return nil;
    return @{@"uuid":uuid,@"cpuType":@(header.cputype),@"cpuSubtype":@(header.cpusubtype & ~CPU_SUBTYPE_MASK),
             @"base":@((uintptr_t)loaded)};
}
static BOOL TWPinned(NSDictionary *image) {
#ifdef TAN_WINDOW_STATE_TESTING
    if(TWTestUUID)return [image[@"uuid"] isEqual:TWTestUUID];
#endif
    if([image[@"cpuType"] intValue]!=CPU_TYPE_ARM64)return NO;
    int subtype=[image[@"cpuSubtype"] intValue];
    return (subtype==CPU_SUBTYPE_ARM64_ALL && [image[@"uuid"] isEqual:@"f9b69109-8b2b-39f9-88cc-1a3d43c1962f"]) ||
           (subtype==2 && [image[@"uuid"] isEqual:@"2792c192-3023-3fe1-b18f-277eb960b1b6"]);
}
static NSString *TWCanonicalImagePath(NSString *path) {
    path=path.stringByStandardizingPath;
    return [path hasPrefix:@"/private/var/"] ? [path substringFromIndex:8] : path;
}
static NSDictionary *TWOriginalImage(void) {
    NSDictionary *found=nil;uint32_t count=_dyld_image_count();
    for(uint32_t i=0;i<count;i++) {
        const char *raw=_dyld_get_image_name(i);
        if(!raw)continue;
        NSString *path=[NSString stringWithUTF8String:raw];
        if(![path.lastPathComponent isEqual:@"TrollOpenJB.dylib"])continue;
        if(found)return nil; // 同名多镜像身份不明确，拒绝。
        NSDictionary *identity=TWImage(_dyld_get_image_header(i));
        if(!identity || !TWPinned(identity))return nil;
        NSMutableDictionary *withPath=[identity mutableCopy];
        withPath[@"path"]=TWCanonicalImagePath(path);found=withPath;
    }
    return count==_dyld_image_count() ? found : nil;
}
static BOOL TWClassOwner(Class cls,NSDictionary *image) {
    // Class是数据指针，不能用函数IMP的PAC规则；以唯一已载镜像的完整路径关联。
    const char *raw=class_getImageName(cls);
    NSString *path=raw ? [NSString stringWithUTF8String:raw] : nil;
    return path && [TWCanonicalImagePath(path) isEqual:image[@"path"]];
}
static double TWFinite(double value,BOOL *valid) { if(!isfinite(value)){*valid=NO;return 0;}return value; }
static id TWNumbers(const double *values,NSUInteger count) {
    NSMutableArray *a=[NSMutableArray array];BOOL valid=YES;
    for(NSUInteger i=0;i<count;i++)[a addObject:@(TWFinite(values[i],&valid))];
    return valid ? (id)a : (id)@{@"status":@"nonFinite"};
}
static NSDictionary *TWGetter(id view,NSString *name,const char *expected,NSDictionary *image,BOOL (^cancel)(void)) {
    if(cancel())return @{@"status":@"cancelled"};
    SEL sel=NSSelectorFromString(name);Method method=class_getInstanceMethod(object_getClass(view),sel);
    if(!method)return @{@"status":@"missing"};
    IMP imp=method_getImplementation(method);
    const void *address=(const void *)imp;
#if __has_feature(ptrauth_calls)
    address=ptrauth_strip(address,ptrauth_key_function_pointer);
#endif
    Dl_info info={0};BOOL located=dladdr(address,&info)!=0;
    NSString *owner=located && info.dli_fname ? [NSString stringWithUTF8String:info.dli_fname].lastPathComponent : @"unknown";
    const char *types=method_getTypeEncoding(method);
    NSMutableDictionary *out=[@{@"types":types ? [NSString stringWithUTF8String:types] : @"",@"owner":owner,
        @"argumentCount":@(method_getNumberOfArguments(method))} mutableCopy];
    if(![owner isEqual:@"TrollOpenJB.dylib"] || (uintptr_t)info.dli_fbase!=[image[@"base"] unsignedLongLongValue]) {
        out[@"status"]=@"ownerMismatch";return out;
    }
    uintptr_t base=[image[@"base"] unsignedLongLongValue];
    if((uintptr_t)address<base){out[@"status"]=@"ownerMismatch";return out;}
    out[@"rva"]=[NSString stringWithFormat:@"0x%llx",(unsigned long long)((uintptr_t)address-base)];
    char *ret=method_copyReturnType(method),*arg0=method_copyArgumentType(method,0),*arg1=method_copyArgumentType(method,1);
    BOOL abi=method_getNumberOfArguments(method)==2 && ret && !strcmp(ret,expected) && arg0 && !strcmp(arg0,"@") && arg1 && !strcmp(arg1,":");
    free(ret);free(arg0);free(arg1);
    if(!abi){out[@"status"]=@"typeMismatch";return out;}
    if(cancel()){out[@"status"]=@"cancelled";return out;}
    @try {
        if(!strcmp(expected,"@")) {
            id object=((id (*)(id,SEL))objc_msgSend)(view,sel);
            if([name isEqual:@"sceneID"] || [name isEqual:@"pendingFullscreenLaunchBundleID"]) {
                // B7428所需标识只分类；不输出原串、identity或description。
                if(object && ![object isKindOfClass:NSString.class])out[@"status"]=@"typeMismatch";
                else {
                    if([name isEqual:@"sceneID"])out[@"value"]=@{@"present":@((BOOL)(object!=nil))};
                    else out[@"value"]=@{@"present":@((BOOL)(object!=nil)),@"translation":@([(NSString *)object isEqualToString:@"com.charlieleung.trollopenjb.fullscreen.translation"])};
                    out[@"status"]=@"ok";
                }
            } else if([name isEqual:@"bundleID"]) {
                if(object && ![object isKindOfClass:NSString.class])out[@"status"]=@"typeMismatch";
                else if([(NSString *)object length]>512)out[@"status"]=@"valueTooLong";
                else {out[@"value"]=object ?: NSNull.null;out[@"status"]=@"ok";}
            } else {out[@"value"]=TWObject(object);out[@"status"]=@"ok";}
        } else if(!strcmp(expected,"d")) {
            double v=((double (*)(id,SEL))objc_msgSend)(view,sel);
            out[@"status"]=isfinite(v) ? @"ok" : @"nonFinite";
            if(isfinite(v))out[@"value"]=@(v);
        } else {
            out[@"value"]=@(((BOOL (*)(id,SEL))objc_msgSend)(view,sel));out[@"status"]=@"ok";
        }
    } @catch(__unused NSException *exception) {out[@"status"]=@"exception";}
    return out;
}
static NSDictionary *TWView(UIView *view,NSDictionary *image,BOOL (^cancel)(void)) {
    NSMutableDictionary *row=[@{@"identity":TWIdentity(view),@"class":TWClass(view),@"mainThread":@(NSThread.isMainThread)} mutableCopy];
    Class cls=object_getClass(view);
    const char *classImage=class_getImageName(cls);
    row[@"classOwner"]=classImage ? [NSString stringWithUTF8String:classImage].lastPathComponent : @"unknown";
    if(!TWClassOwner(cls,image)){row[@"status"]=@"ownerMismatch";return row;}
    NSMutableDictionary *fields=[NSMutableDictionary dictionary];row[@"fields"]=fields;
#define TWUI(KEY,EXPRESSION) if(!cancel()) { @try { fields[@KEY]=(EXPRESSION); } @catch(__unused NSException *e) { fields[@KEY]=@{@"status":@"exception"}; } }
    TWUI("frame",({CGRect r=[view frame];double v[]={r.origin.x,r.origin.y,r.size.width,r.size.height};TWNumbers(v,4);}))
    TWUI("bounds",({CGRect r=[view bounds];double v[]={r.origin.x,r.origin.y,r.size.width,r.size.height};TWNumbers(v,4);}))
    TWUI("center",({CGPoint p=[view center];double v[]={p.x,p.y};TWNumbers(v,2);}))
    TWUI("transform",({CGAffineTransform t=[view transform];double v[]={t.a,t.b,t.c,t.d,t.tx,t.ty};TWNumbers(v,6);}))
    TWUI("hidden",@([view isHidden]))
    TWUI("alpha",({double v=[view alpha];TWNumbers(&v,1);}))
    TWUI("interaction",@([view isUserInteractionEnabled]))
    TWUI("parent",TWObject([view superview]))
    TWUI("window",TWObject([view window]))
#undef TWUI
    NSMutableDictionary *getters=[NSMutableDictionary dictionary];row[@"getters"]=getters;
    for(NSString *name in @[@"bundleID",@"scene",@"pipSceneHandle",@"sceneViewController",@"hostView",@"sceneID",@"pendingFullscreenLaunchBundleID"]) {
        if(cancel())break;getters[name]=TWGetter(view,name,"@",image,cancel);
    }
    for(NSString *name in @[@"miniWindowModeEnabled",@"reusingExistingScene",@"shouldTerminateProcessOnClose",@"isClosingWithKeepAliveAnimation",@"skipBackgroundedUpdateOnImmediateKeepAliveClose",@"didPrelaunchFullscreenDuringHandoff"]) {
        if(cancel())break;getters[name]=TWGetter(view,name,@encode(BOOL),image,cancel);
    }
    if(!cancel())getters[@"visualScale"]=TWGetter(view,@"visualScale","d",image,cancel);
    BOOL partial=NO;
    for(id field in fields.allValues)if([field isKindOfClass:NSDictionary.class] && field[@"status"])partial=YES;
    for(NSDictionary *field in getters.allValues)if(![field[@"status"] isEqual:@"ok"])partial=YES;
    row[@"status"]=cancel() ? @"cancelled" : (partial ? @"partial" : @"sampled");return row;
}
// 只用runtime继承链识别窗口/视图，不调用对象的class/isKindOfClass getter。
static BOOL TWRuntimeAncestry(id object,Class ancestor) {
    if(!ancestor)return NO;
    for(Class cls=object_getClass(object);cls;cls=class_getSuperclass(cls))if(cls==ancestor)return YES;
    return NO;
}
static NSDictionary *TWCollect(BOOL (^cancel)(void)) {
    NSMutableDictionary *out=TWBase(@"collecting");
    if(!NSThread.isMainThread){out[@"status"]=@"wrongThread";return out;}
    NSDictionary *image=TWOriginalImage();
    if(!image){out[@"status"]=@"imageMismatch";return out;}
    out[@"originalImage"]=@{@"basename":@"TrollOpenJB.dylib",@"uuid":image[@"uuid"],@"cpuType":image[@"cpuType"],@"cpuSubtype":image[@"cpuSubtype"]};
    Class target=NSClassFromString(@"TOJBClass012");
    if(!target || !TWClassOwner(target,image)){out[@"status"]=@"ownerMismatch";return out;}
    NSMutableArray *windows=[NSMutableArray array],*errors=[NSMutableArray array];
    NSHashTable *seenWindows=[NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory|NSPointerFunctionsObjectPointerPersonality];
    void (^addWindows)(NSArray *)=^(NSArray *list){
        for(id window in list) {
            if(cancel())break;
            if(!TWRuntimeAncestry(window,UIWindow.class) || [seenWindows containsObject:window])continue;
            if(windows.count>=TWMaxWindows){out[@"truncated"]=@YES;break;}
            [seenWindows addObject:window];[windows addObject:window];
        }
    };
    UIApplication *app=UIApplication.sharedApplication;
    NSUInteger sceneCount=0;
    @try {
        NSSet *scenes=[app.connectedScenes copy];
        for(id scene in scenes) {
            if(cancel())break;
            if(sceneCount++>=TWMaxWindows){out[@"truncated"]=@YES;break;}
            if(TWRuntimeAncestry(scene,UIWindowScene.class))addWindows([[(UIWindowScene *)scene windows] copy]);
        }
    } @catch(__unused NSException *e){[errors addObject:@{@"field":@"connectedScenes",@"status":@"exception"}];}
    // 固定profile要求同时核旧UIApplication窗口表；只在这一读取处抑制弃用提示。
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if(!cancel())@try{addWindows([app.windows copy]);}@catch(__unused NSException *e){[errors addObject:@{@"field":@"windows",@"status":@"exception"}];}
#pragma clang diagnostic pop
    NSMutableArray *stack=[NSMutableArray array],*samples=[NSMutableArray array],*windowIDs=[NSMutableArray array];
    Class dedicated=NSClassFromString(@"TOJBClass015");
    if (!dedicated || !TWClassOwner(dedicated,image)) {
        // 宿主类冲突时无法按原版约束确认搜索范围，不把排除宿主后的空数组报完整。
        out[@"status"]=@"ownerMismatch";return out;
    }
    Class rootSystem=NSClassFromString(@"SBRootSceneWindow");
    for(UIWindow *w in windows) {
        if(cancel())break;
        BOOL originalDedicated=TWRuntimeAncestry(w,dedicated) && TWClassOwner(dedicated,image) && TWClassOwner(object_getClass(w),image);
        BOOL rootDirect=TWRuntimeAncestry(w,rootSystem);
        if(!originalDedicated && !rootDirect)continue;
        [stack addObject:@{@"view":w,@"depth":@0,@"descend":@YES,@"rootDirect":@(rootDirect && !originalDedicated)}];
        [windowIDs addObject:TWObject(w)];
    }
    if(windowIDs.count==0 && !cancel()) {
        out[@"error"]=@"hostRootsMissing";
        [errors addObject:@{@"field":@"hostRoots",@"status":@"hostRootsMissing"}];
    }
    NSHashTable *seen=[NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory|NSPointerFunctionsObjectPointerPersonality];
    while(stack.count && !cancel()) {
        if(seen.count>=TWMaxNodes){out[@"truncated"]=@YES;break;}
        NSDictionary *item=stack.lastObject;[stack removeLastObject];
        UIView *view=item[@"view"];NSUInteger depth=[item[@"depth"] unsignedIntegerValue];
        if([seen containsObject:view])continue;[seen addObject:view];
        // class chain来自runtime元数据，不调用自定义class/description或KVC。
        if(TWRuntimeAncestry(view,target)) {
            [samples addObject:TWView(view,image,cancel)];
            continue; // 原窗是独立挂载；不进入其scene/内容子树。
        }
        if(cancel())break;
        if(![item[@"descend"] boolValue])continue; // Root只采直接子节点，不探系统子树。
        @try {
            NSArray *children=[view.subviews copy]; // 强持有本轮遍历对象。
            if(depth>=TWMaxDepth){if(children.count)out[@"truncated"]=@YES;continue;}
            NSUInteger remaining=TWMaxNodes-seen.count;
            for(id child in children) {
                if(cancel())break;
                if(stack.count>=remaining){out[@"truncated"]=@YES;break;}
                if(TWRuntimeAncestry(child,UIView.class))[stack addObject:@{@"view":child,@"depth":@(depth+1),@"descend":@(![item[@"rootDirect"] boolValue]),@"rootDirect":@NO}];
            }
        } @catch(__unused NSException *e){[errors addObject:@{@"identity":TWIdentity(view),@"field":@"subviews",@"status":@"exception"}];}
    }
    out[@"windows"]=windowIDs;out[@"samples"]=samples;out[@"errors"]=errors;
    out[@"counts"]=@{@"windows":@(windowIDs.count),@"enumeratedWindows":@(windows.count),@"nodes":@(seen.count),@"samples":@(samples.count)};
    BOOL partial=errors.count!=0 || [out[@"truncated"] boolValue];
    for(NSDictionary *sample in samples)if(![sample[@"status"] isEqual:@"sampled"])partial=YES;
    out[@"status"]=cancel() ? @"cancelled" : (partial ? @"partial" : @"ok");return out;
}
static BOOL TWActionArchitectureSupported(NSDictionary *image) {
    return [image[@"cpuType"] intValue]==CPU_TYPE_ARM64 && [image[@"cpuSubtype"] intValue]==2;
}
static NSString *TWActionEntryCheck(NSDictionary *image,const void *address) {
    if(!TWActionArchitectureSupported(image))return @"unsupportedArchitecture";
#ifdef TAN_WINDOW_STATE_TESTING
    // 真实host fixture不在原件RVA；仅显式测试pin匹配时豁免固定RVA/指令。
    if(TWTestUUID && [image[@"uuid"] isEqual:TWTestUUID])return nil;
#endif
    uintptr_t base=[image[@"base"] unsignedLongLongValue];
    if(UINTPTR_MAX-base<0x5E2C4 || (uintptr_t)address!=base+0x5E2C4)return @"entryMismatch";
    static const unsigned char expected[12]={0xa0,0x06,0x00,0xf0,0x00,0xc0,0x27,0x91,0xd7,0x74,0xff,0x17};
    unsigned char actual[12];
    // 一次只读12字节；输入仅来自已核同一原件模块的注册Method IMP。
    if(!TWReadHeaderBytes((uintptr_t)address,actual,sizeof(actual)) || memcmp(actual,expected,sizeof(actual)))return @"entryMismatch";
    return nil;
}
#endif // TW_HAS_UIKIT
NSString *TANWindowStateReceipt(NSString *argument) {
    if(![argument isKindOfClass:NSString.class] || ![argument isEqualToString:@"tojb"])
        return TWJSON(TWBase(@"invalidProfile"));
#if TW_HAS_UIKIT
    NSTimeInterval timeout=1.0;
#ifdef TAN_WINDOW_STATE_TESTING
    timeout=TWTestTimeout;
#endif
    NSString *result=TANEvidenceCaptureOnMain(^NSString *(BOOL (^cancel)(void)){return TWJSON(TWCollect(cancel));},timeout);
    // helper超时/异常也封装固定receipt，不伪装成已完成采样。
    NSData *data=[result dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *value=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if(value[@"format"])return result;
    NSMutableDictionary *failure=TWBase(value[@"status"] ?: @"captureError");
    failure[@"truncated"]=@YES;
    return TWJSON(failure);
#else
    return TWJSON(TWBase(@"unavailable"));
#endif
}

static NSMutableDictionary *TWActionBase(NSString *status,BOOL mayHaveRun,BOOL mainThread) {
    return [@{@"format":@"odebug-window-action-v1",@"profile":@"tojb",@"PID":@(getpid()),
        @"mainThread":@(mainThread),@"status":status,@"action":@"toggle-multiscreen",
        @"actionMayHaveRun":@(mayHaveRun),@"resultVerified":@NO} mutableCopy];
}
NSString *TANWindowActionReceipt(NSString *argument) {
    if(![argument isKindOfClass:NSString.class] || ![argument isEqualToString:@"tojb toggle-multiscreen"])
        return TWJSON(TWActionBase(@"invalidAction",NO,NSThread.isMainThread));
#if TW_HAS_UIKIT
    // 仅该编译期固定selector可调用；不接受类名、selector或地址输入。
    NSObject *gate=[NSObject new];
    NSMutableDictionary *state=[NSMutableDictionary dictionary];
    NSTimeInterval timeout=1.0;
#ifdef TAN_WINDOW_STATE_TESTING
    timeout=TWTestTimeout;
#endif
    NSString *raw=TANEvidenceCaptureOnMain(^NSString *(BOOL (^cancel)(void)){
        NSDictionary *image=TWOriginalImage();
        if(!image)return TWJSON(TWActionBase(@"imageMismatch",NO,NSThread.isMainThread));
#ifdef TAN_WINDOW_STATE_TESTING
        if(TWTestUUID && [image[@"uuid"] isEqual:TWTestUUID] && TWTestActionArchitecture) {
            NSMutableDictionary *fixture=[image mutableCopy];
            fixture[@"cpuType"]=TWTestActionArchitecture[@"cpuType"];
            fixture[@"cpuSubtype"]=TWTestActionArchitecture[@"cpuSubtype"];
            image=fixture;
        }
#endif
        if(!TWActionArchitectureSupported(image))return TWJSON(TWActionBase(@"unsupportedArchitecture",NO,NSThread.isMainThread));
        Class bridge=NSClassFromString(@"TOJBBarGestureBridge");
#ifdef TAN_WINDOW_STATE_TESTING
        if(TWTestActionBridge)bridge=TWTestActionBridge;
#endif
        if(!bridge || !TWClassOwner(bridge,image))return TWJSON(TWActionBase(@"ownerMismatch",NO,NSThread.isMainThread));
        SEL selector=NSSelectorFromString(@"toggleMultiScreenMode");
        Method method=class_getClassMethod(bridge,selector);
        if(!method)return TWJSON(TWActionBase(@"missing",NO,NSThread.isMainThread));
        const void *address=(const void *)method_getImplementation(method);
#if __has_feature(ptrauth_calls)
        address=ptrauth_strip(address,ptrauth_key_function_pointer);
#endif
        Dl_info info={0};BOOL located=dladdr(address,&info)!=0;
        NSString *owner=located && info.dli_fname ? [NSString stringWithUTF8String:info.dli_fname].lastPathComponent : @"unknown";
        const char *types=method_getTypeEncoding(method);
        NSMutableDictionary *metadata=[@{@"selector":@"toggleMultiScreenMode",@"owner":owner,
            @"types":types ? [NSString stringWithUTF8String:types] : @"",@"argumentCount":@(method_getNumberOfArguments(method))} mutableCopy];
        NSMutableDictionary *receipt=TWActionBase(@"ownerMismatch",NO,NSThread.isMainThread);
        receipt[@"method"]=metadata;
        receipt[@"originalImage"]=@{@"basename":@"TrollOpenJB.dylib",@"uuid":image[@"uuid"],@"cpuType":image[@"cpuType"],@"cpuSubtype":image[@"cpuSubtype"]};
        uintptr_t base=[image[@"base"] unsignedLongLongValue];
        if(![owner isEqual:@"TrollOpenJB.dylib"] || (uintptr_t)info.dli_fbase!=base || (uintptr_t)address<base)return TWJSON(receipt);
        metadata[@"rva"]=[NSString stringWithFormat:@"0x%llx",(unsigned long long)((uintptr_t)address-base)];
        char *ret=method_copyReturnType(method),*arg0=method_copyArgumentType(method,0),*arg1=method_copyArgumentType(method,1);
        BOOL valid=method_getNumberOfArguments(method)==2 && ret && !strcmp(ret,"v") && arg0 && !strcmp(arg0,"@") && arg1 && !strcmp(arg1,":");
        free(ret);free(arg0);free(arg1);
        if(!valid){receipt[@"status"]=@"typeMismatch";return TWJSON(receipt);}
        NSString *entryFailure=TWActionEntryCheck(image,address);
        if(entryFailure){receipt[@"status"]=entryFailure;return TWJSON(receipt);}
        @synchronized(gate) {
            // 与回执读取串行，先检查取消再标记可能执行；锁内不做UIKit或业务调用。
            if(cancel()){receipt[@"status"]=@"cancelled";return TWJSON(receipt);}
            state[@"attempted"]=@YES;state[@"receipt"]=[receipt copy];
        }
        // 不裸地址call：调用已注册的固定class selector，异常由公共执行器兜底。
        ((void (*)(id,SEL))objc_msgSend)((id)bridge,selector);
        receipt[@"status"]=@"invoked";receipt[@"actionMayHaveRun"]=@YES;
        return TWJSON(receipt); // 只证明入口返回，不证明多屏结果。
    },timeout);
    NSDictionary *value=[NSJSONSerialization JSONObjectWithData:[raw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    @synchronized(gate) {
        BOOL attempted=[state[@"attempted"] boolValue];
        if(attempted && ![value[@"status"] isEqual:@"invoked"]) {
            NSMutableDictionary *unknown=[state[@"receipt"] mutableCopy] ?: TWActionBase(@"unknown",YES,YES);
            unknown[@"status"]=@"unknown";unknown[@"actionMayHaveRun"]=@YES;
            unknown[@"cause"]=value[@"status"] ?: @"captureError";
            return TWJSON(unknown);
        }
        if(value[@"format"])return raw;
        return TWJSON(TWActionBase(value[@"status"] ?: @"captureError",NO,NSThread.isMainThread));
    }
#else
    return TWJSON(TWActionBase(@"unavailable",NO,NSThread.isMainThread));
#endif
}
