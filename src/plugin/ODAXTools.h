#import "ODAXSession.h"
NS_ASSUME_NONNULL_BEGIN
typedef BOOL (^ODAXTapHandler)(double x, double y, NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT ODResult *ODAXExecuteTool(NSString *name, NSDictionary *params, ODRequest * _Nullable request, ODAXSession *session, ODAXTapHandler _Nullable tap);
NS_ASSUME_NONNULL_END
