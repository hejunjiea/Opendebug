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

/// Minimal authenticated loopback client for odebugd's bounded log and status
/// commands. It never logs or returns the AUTH line and only accepts the exact
/// commands constructed below. Networking is synchronous; call off the main queue.
@interface ODSettingsLogClient : NSObject

+ (nullable NSString *)exportLogsWithToken:(NSString *)token
                                       port:(uint16_t)port
                                    timeout:(NSTimeInterval)timeout
                                      error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSString *)clearLogsWithToken:(NSString *)token
                                      port:(uint16_t)port
                                   timeout:(NSTimeInterval)timeout
                                     error:(NSError * _Nullable * _Nullable)error;

/// Reads the daemon-owned runtime snapshot. Returns the snapshot dictionary
/// only for a matching successful status.read RPC response.
+ (nullable NSDictionary<NSString *, id> *)statusSnapshotWithToken:(NSString *)token
                                                               port:(uint16_t)port
                                                            timeout:(NSTimeInterval)timeout
                                                              error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
