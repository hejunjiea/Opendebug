#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, TANREResult) {
    TANREResultNotHandled = 0,
    TANREResultHandled,
    TANREResultRewrite,
};

FOUNDATION_EXPORT TANREResult TANREHandleCommand(NSString *raw,
                                                  NSString **response,
                                                  NSString **rewrittenCommand);
FOUNDATION_EXPORT void TANREBeginCommand(NSString *command);
FOUNDATION_EXPORT void TANREAppendOutput(NSString *output);
FOUNDATION_EXPORT NSString *TANREEvidenceCurrentPath(void);
