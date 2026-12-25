#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach/mach.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <fcntl.h>
#import <pthread.h>
#import <dispatch/dispatch.h>
#import <unistd.h>
#import "../src/plugin/TANReverseEvidence.h"
#import "../src/plugin/TANHookConsole.h"
static unsigned writes;
static char lastHookLine[2048];
static char previousHookLine[2048];
// 只模拟一个可写日志文件，避免把四个fallback路径的同一条输出计四次。
static int fixture_open(const char *path,int flags,...) {
 return strcmp(path,"/var/jb/tmp/ODebugHook.log")==0 ? 123 : -1;
}
static ssize_t fixture_write(int fd,const void *bytes,size_t count) {
 memcpy(previousHookLine,lastHookLine,sizeof(previousHookLine));
 writes++;size_t n=count<sizeof(lastHookLine)-1?count:sizeof(lastHookLine)-1;
 memcpy(lastHookLine,bytes,n);lastHookLine[n]='\0';return (ssize_t)count;
}
static int fixture_close(int fd) { return 0; }
#define open fixture_open
#define write fixture_write
#define close fixture_close
#ifndef TAN_HOOK_IMPLEMENTATION
#define TAN_HOOK_IMPLEMENTATION "../src/plugin/TANHookConsole.m"
#endif
#define TAN_HOOK_METADATA_FIXTURE 1
#import TAN_HOOK_IMPLEMENTATION
#undef open
#undef write
#undef close
void TANREAppendOutput(NSString *output) {}
static unsigned swizzles;
void MSHookMessageEx(Class cls,SEL selector,IMP replacement,IMP *original) {
 Method method=class_getInstanceMethod(cls,selector);
 if(!method)abort();
 *original=method_getImplementation(method);
 method_setImplementation(method,replacement);
 swizzles++;
}
static unsigned originals,unrequestedGetters;
static id expectedSelf,expectedFirst,expectedSecond;
static SEL expectedSelector;
static unsigned twoObjectCalls;
@interface TOJBClass009 : NSObject
- (void)layoutSubviews;
- (id)buttons;
- (id)buttonFinalCenters;
- (TANLayoutPt)TOJBMETHOD110:(TANLayoutPt)point canvasSize:(TANLayoutSz)size;
- (void)twoObjectUpdate:(id)first context:(id)second;
@end
@implementation TOJBClass009
- (void)layoutSubviews { originals++; }
- (id)buttons { unrequestedGetters++;return nil; }
- (id)buttonFinalCenters { unrequestedGetters++;return nil; }
- (TANLayoutPt)TOJBMETHOD110:(TANLayoutPt)point canvasSize:(TANLayoutSz)size { originals++;return (TANLayoutPt){point.x+size.w,point.y+size.h}; }
- (void)twoObjectUpdate:(id)first context:(id)second {
 if(self!=expectedSelf || _cmd!=expectedSelector || first!=expectedFirst || second!=expectedSecond)abort();
 twoObjectCalls++;
}
@end
@interface TOJBChild009 : TOJBClass009
@end
@implementation TOJBChild009
@end
@interface TOJBOther009 : NSObject
- (void)twoObjectUpdate:(id)first context:(id)second;
- (void)layoutSubviews;
@end
static unsigned otherCalls;
@implementation TOJBOther009
- (void)twoObjectUpdate:(id)first context:(id)second {
 if(self!=expectedSelf || _cmd!=expectedSelector || first!=expectedFirst || second!=expectedSecond)abort();
 otherCalls++;
}
- (void)layoutSubviews { originals++; }
@end
// 真实 method swizzle 后，原 IMP 在后台停于受控信号；全局期望值直至 done 才改。
static id inflightSelf,inflightFirst,inflightSecond;
static SEL inflightSelector;
static dispatch_semaphore_t inflightEntered,inflightRelease;
static unsigned inflightEntries,inflightExits,newTargetCalls;
@interface TOJBInflightBase : NSObject
- (void)update:(id)first context:(id)second;
@end
@implementation TOJBInflightBase
- (void)update:(id)first context:(id)second {
 if(self!=inflightSelf || _cmd!=inflightSelector || first!=inflightFirst || second!=inflightSecond)abort();
 inflightEntries++;
 dispatch_semaphore_signal(inflightEntered);
 if(dispatch_semaphore_wait(inflightRelease,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))!=0)abort();
 if(self!=inflightSelf || _cmd!=inflightSelector || first!=inflightFirst || second!=inflightSecond)abort();
 inflightExits++;
}
@end
@interface TOJBInflightChild : TOJBInflightBase
@end
@implementation TOJBInflightChild
@end
@interface TOJBInflightOther : NSObject
- (void)update:(id)first context:(id)second;
@end
@implementation TOJBInflightOther
- (void)update:(id)first context:(id)second {
 if(self!=inflightSelf || _cmd!=inflightSelector || first!=inflightFirst || second!=inflightSecond)abort();
 newTargetCalls++;
}
@end
// 真实swizzle边界：只核日志身份、完成顺序和额外保活，不模拟关闭业务。
@class TOJBTraceCloseFixture;
static unsigned closeFixtureCalls,closeFixtureBodyWrites,nilSetterCalls;
static __unsafe_unretained id closeFixtureExpectedValue;
static TOJBTraceCloseFixture *externalCloseOwner;
@interface TOJBTraceCloseFixture : NSObject
- (void)closeEntry;
- (void)setSceneValue:(id)value;
- (void)throwingEntry;
- (void)throwingValue:(id)value;
- (void)dropExternalOwner;
- (id)scene;
@end
@implementation TOJBTraceCloseFixture
- (void)closeEntry { closeFixtureCalls++;closeFixtureBodyWrites=writes; }
- (void)setSceneValue:(id)value {
 if(value!=closeFixtureExpectedValue)abort();nilSetterCalls++;closeFixtureBodyWrites=writes;
}
- (void)throwingEntry { [NSException raise:@"fixture" format:@"expected"]; }
- (void)throwingValue:(id)value { [NSException raise:@"fixture" format:@"expected"]; }
- (void)dropExternalOwner { externalCloseOwner=nil; }
- (id)scene { unrequestedGetters++;return nil; }
@end
// CGPoint 命中链：必须用真实 CGPoint 让 encoding 为 {CGPoint=dd}，
// 验证 @@:{CGPoint=dd}@ / B@:{CGPoint=dd}@ 模板按 HFA 转发结构体与 event。
static unsigned hitTestCalls,pointInsideCalls;
static CGPoint lastHitPoint,lastInsidePoint;
static __unsafe_unretained id lastHitEvent,lastInsideEvent;
static __unsafe_unretained id hitReturnSentinel;
@interface TOJBTouchFixture : NSObject
- (id)hitTest:(CGPoint)point withEvent:(id)event;
- (BOOL)pointInside:(CGPoint)point withEvent:(id)event;
@end
@implementation TOJBTouchFixture
- (id)hitTest:(CGPoint)point withEvent:(id)event {
 hitTestCalls++;lastHitPoint=point;lastHitEvent=event;return hitReturnSentinel;
}
- (BOOL)pointInside:(CGPoint)point withEvent:(id)event {
 pointInsideCalls++;lastInsidePoint=point;lastInsideEvent=event;return YES;
}
@end
int main(void) { @autoreleasepool {
 Class cls=TOJBClass009.class;SEL selector=@selector(layoutSubviews);
 tan_hookSlots[0].cls=cls;tan_hookSlots[0].sel=selector;
 tan_hookSlots[0].origTramp=method_getImplementation(class_getInstanceMethod(cls,selector));
 tan_hookSlots[0].rawImp=tan_hookSlots[0].origTramp;tan_hookSlots[0].inUse=1;
 tan_hook_v([TOJBClass009 new],selector);
 SEL pointSelector=@selector(TOJBMETHOD110:canvasSize:);
 tan_hookSlots[1].cls=cls;tan_hookSlots[1].sel=pointSelector;
 tan_hookSlots[1].origTramp=method_getImplementation(class_getInstanceMethod(cls,pointSelector));
 tan_hookSlots[1].rawImp=tan_hookSlots[1].origTramp;tan_hookSlots[1].inUse=1;
 TANLayoutPt point=tan_hook_PtPtSz([TOJBClass009 new],pointSelector,(TANLayoutPt){2,3},(TANLayoutSz){5,7});
 if(point.x!=7 || point.y!=10)return 2;
 // 接收者是挂载类的子类时，orig 槽位要沿继承链命中；否则模板会跳过原方法并回退 0。
 TANLayoutPt childPoint=tan_hook_PtPtSz([TOJBChild009 new],pointSelector,(TANLayoutPt){2,3},(TANLayoutSz){5,7});
 if(childPoint.x!=7 || childPoint.y!=10){
   fprintf(stderr,"FAIL: inherited value template skipped original: (%.1f,%.1f)\n",childPoint.x,childPoint.y);
   return 32;
 }
 TOJBClass009 *subject=[TOJBClass009 new];
 SEL twoSelector=@selector(twoObjectUpdate:context:);
 Method twoMethod=class_getInstanceMethod(cls,twoSelector);
 if(strcmp(method_getTypeEncoding(twoMethod),"v32@0:8@16@24")!=0)return 3;
 NSString *hookError=nil;
 if(!tan_hookMethodWithExpiry(cls,twoSelector,0,&hookError) || swizzles!=1)return 4;
 IMP twoImp=method_getImplementation(twoMethod);
 if(!twoImp || twoImp==tan_hookSlots[2].rawImp)return 11;
 expectedSelf=subject;expectedSelector=twoSelector;
 expectedFirst=[NSObject new];expectedSecond=[NSObject new];
 [subject twoObjectUpdate:expectedFirst context:expectedSecond];
 if(!strstr(lastHookLine,"thread=") ||
    !strstr(lastHookLine," -[TOJBClass009 twoObjectUpdate:context:] main=1"))return 6;
 expectedFirst=nil;expectedSecond=nil;
 [subject twoObjectUpdate:nil context:nil];
 if(twoObjectCalls!=2 || unrequestedGetters!=0)return 5;
 dispatch_semaphore_t done=dispatch_semaphore_create(0);
 expectedFirst=[NSObject new];expectedSecond=[NSObject new];
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
   [subject twoObjectUpdate:expectedFirst context:expectedSecond];
   dispatch_semaphore_signal(done);
 });
 if(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))!=0)return 7;
 if(!strstr(lastHookLine,"thread=") ||
    !strstr(lastHookLine," -[TOJBClass009 twoObjectUpdate:context:] main=0"))return 8;
 if(twoObjectCalls!=3 || unrequestedGetters!=0)return 9;
 TOJBChild009 *child=[TOJBChild009 new];
 expectedSelf=child;expectedFirst=[NSObject new];expectedSecond=[NSObject new];
 [child twoObjectUpdate:expectedFirst context:expectedSecond];
 if(twoObjectCalls!=4 || unrequestedGetters!=0){
   fprintf(stderr,"FAIL: inherited vII skipped original: calls=%u getters=%u\n",twoObjectCalls,unrequestedGetters);
   return 10;
 }
 unsigned beforeOverlap=swizzles;
 hookError=nil;
 if(tan_hookMethodWithExpiry(TOJBChild009.class,twoSelector,0,&hookError) ||
    swizzles!=beforeOverlap || hookError.length==0)return 12;
 Class owner=tan_hookSlots[2].cls;SEL savedSelector=tan_hookSlots[2].sel;
 IMP savedOrig=tan_hookSlots[2].origTramp;
 hookError=nil;
 if(!tan_unhookMethod(cls,twoSelector,&hookError))return 13;
 if(tan_hookSlots[2].inUse)return 14;
 expectedSelf=subject;expectedFirst=nil;expectedSecond=nil;
 ((void (*)(id,SEL,id,id))twoImp)(subject,twoSelector,nil,nil);
 if(twoObjectCalls!=5)return 15;
 TOJBOther009 *other=[TOJBOther009 new];
 hookError=nil;
 if(!tan_hookMethodWithExpiry(TOJBOther009.class,twoSelector,0,&hookError))return 16;
 if(tan_hookSlots[2].cls!=owner || tan_hookSlots[2].sel!=savedSelector ||
    tan_hookSlots[2].origTramp!=savedOrig || tan_hookSlots[2].inUse)return 17;
 expectedSelf=other;expectedFirst=nil;expectedSecond=nil;
 [other twoObjectUpdate:nil context:nil];
 if(otherCalls!=1)return 18;
 SEL ordinarySelector=@selector(layoutSubviews);
 hookError=nil;
 if(!tan_hookMethodWithExpiry(TOJBOther009.class,ordinarySelector,0,&hookError))return 19;
 if(tan_hookSlots[2].cls!=owner || tan_hookSlots[2].origTramp!=savedOrig ||
    tan_hookSlots[2].inUse)return 20;
 [other layoutSubviews];
 if(originals!=4)return 21;
 // 后台已进入旧原 IMP 才做移除与不同目标安装；信号保障所有全局读写顺序。
 SEL inflightMethod=@selector(update:context:);
 hookError=nil;
 if(!tan_hookMethodWithExpiry(TOJBInflightBase.class,inflightMethod,0,&hookError))return 22;
 int oldIndex=tan_hookSlotIndex(TOJBInflightBase.class,inflightMethod);
 if(oldIndex<0)return 23;
 Class oldOwner=tan_hookSlots[oldIndex].cls;
 SEL oldSelector=tan_hookSlots[oldIndex].sel;
 IMP oldOrig=tan_hookSlots[oldIndex].origTramp;
 TOJBInflightChild *inflightChild=[TOJBInflightChild new];
 inflightSelf=inflightChild;inflightSelector=inflightMethod;
 inflightFirst=[NSObject new];inflightSecond=[NSObject new];
 inflightEntered=dispatch_semaphore_create(0);inflightRelease=dispatch_semaphore_create(0);
 dispatch_semaphore_t inflightDone=dispatch_semaphore_create(0);
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
   [inflightChild update:inflightFirst context:inflightSecond];
   dispatch_semaphore_signal(inflightDone);
 });
 if(dispatch_semaphore_wait(inflightEntered,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))!=0)return 24;
 if(inflightEntries!=1 || inflightExits!=0)return 25;
 hookError=nil;
 if(!tan_unhookMethod(TOJBInflightBase.class,inflightMethod,&hookError))return 26;
 hookError=nil;
 if(!tan_hookMethodWithExpiry(TOJBInflightOther.class,inflightMethod,0,&hookError))return 27;
 int newIndex=tan_hookSlotIndex(TOJBInflightOther.class,inflightMethod);
 if(newIndex<0 || newIndex==oldIndex || !tan_hookSlots[oldIndex].retiredVII ||
    tan_hookSlots[oldIndex].cls!=oldOwner || tan_hookSlots[oldIndex].sel!=oldSelector ||
    tan_hookSlots[oldIndex].origTramp!=oldOrig || tan_hookSlots[oldIndex].inUse)return 28;
 dispatch_semaphore_signal(inflightRelease);
 if(dispatch_semaphore_wait(inflightDone,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))!=0)return 29;
 if(inflightEntries!=1 || inflightExits!=1 || unrequestedGetters!=0)return 30;
 TOJBInflightOther *newTarget=[TOJBInflightOther new];
 inflightSelf=newTarget;inflightFirst=[NSObject new];inflightSecond=[NSObject new];
 [newTarget update:inflightFirst context:inflightSecond];
 if(newTargetCalls!=1 || inflightEntries!=1 || inflightExits!=1)return 31;
 if(originals!=4||unrequestedGetters!=0||writes==0){fprintf(stderr,"FAIL: original=%u unexpectedGetters=%u logs=%u\n",originals,unrequestedGetters,writes);return 1;}
 __weak TOJBTraceCloseFixture *weakFixture;
 @autoreleasepool {
  TOJBTraceCloseFixture *fixture=[TOJBTraceCloseFixture new];weakFixture=fixture;
  char identity[96];snprintf(identity,sizeof(identity),"receiver=%p",(__bridge const void *)fixture);
  hookError=nil;
  if(!tan_hookMethodWithExpiry(TOJBTraceCloseFixture.class,@selector(closeEntry),0,&hookError))return 32;
  unsigned before=writes;[fixture closeEntry];
  if(!strstr(lastHookLine,identity)){
   fprintf(stderr,"FAIL: trace receiver identity missing\n");return 33;
  }
  if(closeFixtureCalls!=1 || closeFixtureBodyWrites!=before+1 || writes!=before+2 ||
     !strstr(previousHookLine,"[TANHook]") || !strstr(previousHookLine,identity) ||
     !strstr(lastHookLine,"[TANHookReturn]") || !strstr(lastHookLine,"main=1")) {
   fprintf(stderr,"FAIL: return order calls=%u before=%u body=%u after=%u\n%s%s",
       closeFixtureCalls,before,closeFixtureBodyWrites,writes,previousHookLine,lastHookLine);return 34;
  }
  unsigned long long enterSequence=strtoull(strstr(previousHookLine,"seq=")+4,NULL,10);
  unsigned long long returnSequence=strtoull(strstr(lastHookLine,"seq=")+4,NULL,10);
  if(returnSequence<=enterSequence)return 35;
  hookError=nil;
  if(!tan_hookMethodWithExpiry(TOJBTraceCloseFixture.class,@selector(setSceneValue:),0,&hookError))return 36;
  before=writes;[fixture setSceneValue:nil];
  if(nilSetterCalls!=1 || closeFixtureBodyWrites!=before+1 || writes!=before+2 ||
     !strstr(previousHookLine,identity) || !strstr(lastHookLine,identity) ||
     !strstr(lastHookLine,"[TANHookReturn]") || strstr(lastHookLine,"arg0Class="))return 37;
  __weak id weakArgument;
  @autoreleasepool {
   id value=[NSObject new];weakArgument=value;closeFixtureExpectedValue=value;
   char argument[96];snprintf(argument,sizeof(argument),"arg0=%p",(__bridge const void *)value);
   before=writes;[fixture setSceneValue:value];
   if(nilSetterCalls!=2 || closeFixtureBodyWrites!=before+1 || writes!=before+2 ||
      !strstr(previousHookLine,argument) ||
      !strstr(lastHookLine,identity) || strstr(lastHookLine,"arg0Class="))return 41;
  }
  closeFixtureExpectedValue=nil;
  if(weakArgument!=nil)return 42;
 }
 if(weakFixture!=nil || unrequestedGetters!=0) {
  fprintf(stderr,"FAIL: retained receiver=%d extra getters=%u\n",weakFixture!=nil,unrequestedGetters);return 40;
 }
 @autoreleasepool {
  externalCloseOwner=[TOJBTraceCloseFixture new];weakFixture=externalCloseOwner;
  __unsafe_unretained TOJBTraceCloseFixture *unowned=externalCloseOwner;
  const void *rawIdentity=(__bridge const void *)unowned;
  hookError=nil;
  if(!tan_hookMethodWithExpiry(TOJBTraceCloseFixture.class,@selector(dropExternalOwner),0,&hookError))return 43;
  [unowned dropExternalOwner];
  if(externalCloseOwner!=nil || weakFixture!=nil)return 44;
  char identity[96];snprintf(identity,sizeof(identity),"receiver=%p",rawIdentity);
  if(!strstr(lastHookLine,"[TANHookReturn]") || !strstr(lastHookLine,identity))return 45;
  // opaque指针并非可读对象；完成记录若尝试解引用会失败。仅主机纯C边界测试。
  tan_hookEmitVoidReturn(TOJBTraceCloseFixture.class,@selector(closeEntry),(const void *)(uintptr_t)1);
  if(!strstr(lastHookLine,"receiver=0x1"))return 46;
 }
 // 正常返回的弱引用释放与异常传播分开测。现有编译配置未启用ARC异常清理，
 // 旧hook本身的id参数在抛异常时也可能保留；本改动不改变该既有所有权策略。
 @autoreleasepool {
  TOJBTraceCloseFixture *throwFixture=[TOJBTraceCloseFixture new];
  hookError=nil;
  if(!tan_hookMethodWithExpiry(TOJBTraceCloseFixture.class,@selector(throwingEntry),0,&hookError))return 38;
  unsigned before=writes;BOOL caught=NO;
  @try { [throwFixture throwingEntry]; } @catch(NSException *exception) { caught=YES; }
  if(!caught || writes!=before+1 || strstr(lastHookLine,"[TANHookReturn]"))return 39;
  hookError=nil;
  if(!tan_hookMethodWithExpiry(TOJBTraceCloseFixture.class,@selector(throwingValue:),0,&hookError))return 47;
  before=writes;caught=NO;
  @try { [throwFixture throwingValue:nil]; } @catch(NSException *exception) { caught=YES; }
  if(!caught || writes!=before+1 || strstr(lastHookLine,"[TANHookReturn]"))return 48;
 }
 // CGPoint 命中链：真实消息发送走 HFA，验证结构体与 event 原样转发、返回值不变。
 @autoreleasepool {
  TOJBTouchFixture *touch=[TOJBTouchFixture new];
  id sentinel=[NSObject new];hitReturnSentinel=sentinel;
  id hitEvent=[NSObject new];
  hookError=nil;
  if(!tan_hookMethodWithExpiry(TOJBTouchFixture.class,@selector(hitTest:withEvent:),0,&hookError))return 49;
  id result=[touch hitTest:CGPointMake(12.5,34.25) withEvent:hitEvent];
  if(hitTestCalls!=1 || lastHitPoint.x!=12.5 || lastHitPoint.y!=34.25 ||
     lastHitEvent!=hitEvent || result!=sentinel)return 50;
  if(!strstr(lastHookLine,"point=(12.500,34.250)"))return 51;
  id insideEvent=[NSObject new];
  hookError=nil;
  if(!tan_hookMethodWithExpiry(TOJBTouchFixture.class,@selector(pointInside:withEvent:),0,&hookError))return 52;
  BOOL inside=[touch pointInside:CGPointMake(7.0,8.0) withEvent:insideEvent];
  if(!inside || pointInsideCalls!=1 || lastInsidePoint.x!=7.0 || lastInsidePoint.y!=8.0 ||
     lastInsideEvent!=insideEvent)return 53;
  if(!strstr(lastHookLine,"point=(7.000,8.000)"))return 54;
  hitReturnSentinel=nil;
 }
 puts("PASS: v0/layout trace emits metadata, forwards exact arguments/results, and calls no extra getters");
 }return 0;}
