#import <UIKit/UIKit.h>
#import <float.h>
#define TAN_VCDUMP_TESTING 1
#import "../src/plugin/TANDebugVCDump.m"
@implementation UIResponder
@end
@implementation UIView
@end
@implementation UIViewController
@end
@implementation UIWindow
@end
@implementation UIApplication
+ (instancetype)sharedApplication { static UIApplication *app; if (!app) app=[self new]; return app; }
@end
static void Check(BOOL ok,const char *why) { if(!ok){fprintf(stderr,"FAIL: %s\n",why);exit(1);} }
static NSUInteger Count(NSString *s,NSString *needle) { return [[s componentsSeparatedByString:needle] count]-1; }
int main(void) { @autoreleasepool {
    UIApplication *app=[UIApplication sharedApplication];
    UIWindow *w=[UIWindow new]; w.frame=CGRectMake(0,0,430,932); app.keyWindow=w; app.windows=@[w,w];
    UIView *cur=w;
    for(int i=0;i<130;i++){UIView *v=[UIView new]; cur.subviews=@[v];cur=v;}
    NSString *deep=TANVCDumpKeyWindowToString();
    Check(deep.length<524288,"deep output budget"); Check([deep containsString:@"[truncated"],"depth marker");
    NSMutableArray *wide=[NSMutableArray array];for(int i=0;i<5000;i++)[wide addObject:[UIView new]];w.subviews=wide;
    NSString *tree=TANVCDumpAllWindowsToStringFiltered(@"");
    Check(Count(tree,@"[window]")==1,"duplicate window skipped");
    Check(Count(tree,@"<UIView>")<=4095,"node budget");
    Check([tree containsString:@"[truncated"],"node marker");
    NSMutableArray *manyWindows=[NSMutableArray array];for(int i=0;i<70;i++)[manyWindows addObject:[UIWindow new]];
    app.windows=manyWindows;w.subviews=@[];
    NSString *windowText=TANVCDumpAllWindowsToStringFiltered(@"");
    Check(Count(windowText,@"[window]")==64,"window budget");
    Check([windowText containsString:@"[truncated"],"window marker");
    app.windows=@[w];
    NSMutableArray *large=[NSMutableArray array];for(int i=0;i<1500;i++){UIView *v=[UIView new];v.frame=CGRectMake(DBL_MAX,DBL_MAX,DBL_MAX,DBL_MAX);[large addObject:v];}w.subviews=large;
    NSString *big=TANVCDumpAllWindowsToStringFiltered(@"");
    Check([big lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=512*1024,"byte budget");
    Check([big containsString:@"[truncated"],"byte marker");
    __block NSUInteger cancellations=0;
    NSString *cancelled=TANVCDumpAllWindowsToStringFilteredWithCancellation(@"",^BOOL{return ++cancellations>3;});
    Check([cancelled containsString:@"[truncated"],"cooperative cancel marker");
    Check(Count(cancelled,@"<UIView>")<10,"cancel stops the active walk");
    UIView *loop=[UIView new]; UIView *other=[UIView new];loop.nextResponder=other;other.nextResponder=loop;
    Check(TANVCDumpViewControllerForView(loop)==nil,"responder cycle");
    UIView *longChain=[UIView new];UIResponder *r=longChain;for(int i=0;i<140;i++){UIResponder *n=[UIResponder new];r.nextResponder=n;r=n;}r.nextResponder=[UIViewController new];
    Check(TANVCDumpViewControllerForView(longChain)==nil,"responder 128 limit");
    puts("PASS: bounded real walker graph");
}return 0;}
