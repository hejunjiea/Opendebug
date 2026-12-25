#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Length-prefixed JSON client for the isolated OCR worker (`odebug-ocr-worker`).
/// The worker is spawned lazily on the first request, reused across requests, and killed and
/// reaped on any protocol error, timeout, cancellation or explicit -shutdown. The worker exits
/// by itself after 60 s idle; the next request transparently spawns a fresh one.
/// All inference (Vision and PaddleOCR) happens inside the worker, never in the host process.
@interface ODOCRWorkerClient : NSObject

- (instancetype)initWithWorkerPath:(NSString *)workerPath
                         resources:(NSString *)resourcesDirectory NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Path of the worker executable and its resource directory (for diagnostics and tests).
@property (nonatomic, readonly, copy) NSString *workerPath;
@property (nonatomic, readonly, copy) NSString *resourcesDirectory;

/// Current worker process id, or 0 when no live worker is owned by this client.
@property (nonatomic, readonly) pid_t workerPID;

/// Sends one JSON object and waits up to `timeout` seconds (clamped to 0.05...120) for the
/// response. Returns the decoded response object, or nil with `error` set. An application-level
/// `{"error": "..."}` response returns nil and the worker's message; the worker stays warm.
/// Transport failures, malformed frames, timeouts and cancellation discard the worker.
- (nullable NSDictionary<NSString *, id> *)sendRequest:(NSDictionary<NSString *, id> *)request
                                                timeout:(NSTimeInterval)timeout
                                              cancelled:(nullable BOOL (^)(void))cancelled
                                                  error:(NSString * _Nullable * _Nullable)error;

/// Kills and reaps the worker, closing all descriptors. Safe to call repeatedly.
- (void)shutdown;

@end

NS_ASSUME_NONNULL_END
