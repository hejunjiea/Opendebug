#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#define NSStringFromCGRect(rect) NSStringFromRect(rect)
typedef NS_ENUM(NSInteger, UIApplicationState) { UIApplicationStateActive = 0, UIApplicationStateInactive = 1 };
@interface UIResponder : NSObject
@property(nonatomic,strong) UIResponder *nextResponder;
@end
@interface UIView : UIResponder
@property(nonatomic) CGRect frame;
@property(nonatomic,strong) NSArray<UIView *> *subviews;
@end
@interface UIViewController : UIResponder
@property(nonatomic,strong) UIViewController *presentedViewController;
@property(nonatomic,strong) UIViewController *topViewController;
@property(nonatomic,strong) UIViewController *selectedViewController;
@property(nonatomic,strong) NSArray<UIViewController *> *childViewControllers;
@end
@interface UIWindow : UIView
@property(nonatomic,strong) UIViewController *rootViewController;
@end
@interface UIApplication : NSObject
+ (instancetype)sharedApplication;
@property(nonatomic,strong) UIWindow *keyWindow;
@property(nonatomic,strong) NSArray<UIWindow *> *windows;
@property(nonatomic) UIApplicationState applicationState;
@end
