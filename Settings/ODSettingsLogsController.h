#import <UIKit/UIKit.h>

/// Runtime log viewer for the three files managed by odebugd. Export uses the
/// system share sheet; clearing is confirmed and performed by the daemon so
/// Settings does not need filesystem permissions for root-owned logs.
@interface ODSettingsLogsController : UIViewController
@end
