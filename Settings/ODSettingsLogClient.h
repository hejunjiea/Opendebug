#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const ODSettingsLogClientErrorDomain;
FOUNDATION_EXPORT NSString * const ODSettingsLogClientResponseKey;
FOUNDATION_EXPORT uint16_t const ODSettingsLogClientDefaultPort;

typedef NS_ENUM(NSInteger, ODSettingsLogClientError) {
    ODSettingsLogClientErrorInvalidArgument = 1,
    ODSettingsLogClientErrorConnectFailed = 2,
    ODSettingsLogClientErrorSendFailed = 3,
    ODSettingsLogClientErrorReceiveFailed = 4,
    ODSettingsLogClientErrorTimeout = 5,
    ODSettingsLogClientErrorInvalidResponse = 6,
    ODSettingsLogClientErrorRejected = 7,
};

/// Minimal authenticated loopback client for odebugd's log whitelist commands.
/// It never logs or returns the AUTH line and only accepts the exact commands
/// constructed below. Networking is synchronous; call from a background queue.
@interface ODSettingsLogClient : NSObject

+ (nullable NSString *)exportLogsWithToken:(NSString *)token
                                       port:(uint16_t)port
                                    timeout:(NSTimeInterval)timeout
                                      error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSString *)clearLogsWithToken:(NSString *)token
                                      port:(uint16_t)port
                                   timeout:(NSTimeInterval)timeout
                                     error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
