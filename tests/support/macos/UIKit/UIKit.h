#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, UIInterfaceOrientation) {
    UIInterfaceOrientationUnknown = 0,
    UIInterfaceOrientationPortrait = 1,
    UIInterfaceOrientationPortraitUpsideDown = 2,
    UIInterfaceOrientationLandscapeLeft = 3,
    UIInterfaceOrientationLandscapeRight = 4,
};

@interface UIViewController : NSObject
@end

@interface UIView : NSObject
@end

@interface UIWindow : UIView
@end

@interface UIApplication : NSObject
+ (UIApplication *)sharedApplication;
@end
