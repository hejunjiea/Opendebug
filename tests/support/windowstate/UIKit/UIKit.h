#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
@interface UIView : NSObject
@property(nonatomic) CGRect frame,bounds;
@property(nonatomic) CGPoint center;
@property(nonatomic) CGAffineTransform transform;
@property(nonatomic,getter=isHidden) BOOL hidden;
@property(nonatomic,getter=isUserInteractionEnabled) BOOL userInteractionEnabled;
@property(nonatomic) CGFloat alpha;
@property(nonatomic,strong) NSArray<UIView *> *subviews;
@property(nonatomic,weak) UIView *superview;
@property(nonatomic,weak) id window;
@end
@interface UIWindow : UIView
@end
@interface UIWindowScene : NSObject
@property(nonatomic,strong) NSArray<UIWindow *> *windows;
@end
@interface UIApplication : NSObject
+ (instancetype)sharedApplication;
@property(nonatomic,strong) NSSet *connectedScenes;
@property(nonatomic,strong) NSArray<UIWindow *> *windows;
@end
