#import "ODLog.h"

static NSString *ODSanitizeLogMessage(NSString *message) {
    if (![message isKindOfClass:[NSString class]] || message.length == 0) {
        return @"";
    }
    NSString *flat = [message stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    flat = [flat stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    flat = [flat stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    if (flat.length > 160) {
        flat = [[flat substringToIndex:160] stringByAppendingString:@"…"];
    }
    return flat;
}

@interface ODLogEntry ()
- (instancetype)initWithTimestamp:(NSDate *)timestamp
                        requestID:(nullable NSString *)requestID
                       capability:(NSString *)capability
                           status:(ODResultStatus)status
                             code:(ODCode)code
                       durationMs:(NSTimeInterval)durationMs
                          message:(NSString *)message;
@end

@implementation ODLogEntry

- (instancetype)initWithTimestamp:(NSDate *)timestamp
                        requestID:(nullable NSString *)requestID
                       capability:(NSString *)capability
                           status:(ODResultStatus)status
                             code:(ODCode)code
                       durationMs:(NSTimeInterval)durationMs
                          message:(NSString *)message {
    self = [super init];
    if (self) {
        _timestamp = [timestamp copy];
        _requestID = [requestID copy];
        _capability = [capability copy];
        _status = status;
        _code = code;
        _durationMs = durationMs;
        _message = [ODSanitizeLogMessage(message) copy];
    }
    return self;
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    return @{
        @"timestamp": [formatter stringFromDate:self.timestamp],
        @"request_id": self.requestID ?: [NSNull null],
        @"capability": self.capability,
        @"status": @(self.status),
        @"code": @(self.code),
        @"duration_ms": @(self.durationMs),
        @"message": self.message,
    };
}

@end

@interface ODLog () {
    NSMutableArray<ODLogEntry *> *_entries;
    NSLock *_lock;
}
@end

@implementation ODLog

+ (instancetype)sharedLog {
    static ODLog *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[self alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _entries = [NSMutableArray array];
        _lock = [[NSLock alloc] init];
        _consoleEnabled = YES;
        _maxEntries = 500;
    }
    return self;
}

- (void)setMaxEntries:(NSUInteger)maxEntries {
    if (maxEntries < 1) {
        maxEntries = 1;
    } else if (maxEntries > 5000) {
        maxEntries = 5000;
    }
    [_lock lock];
    _maxEntries = maxEntries;
    [self trimLocked];
    [_lock unlock];
}

- (void)trimLocked {
    while (_entries.count > _maxEntries) {
        [_entries removeObjectAtIndex:0];
    }
}

- (void)logRequestID:(nullable NSString *)requestID
          capability:(NSString *)capability
              result:(nullable ODResult *)result
          durationMs:(NSTimeInterval)durationMs {
    if (!isfinite(durationMs) || durationMs < 0) {
        durationMs = 0;
    }
    ODResultStatus status = result ? result.status : ODResultStatusUnknown;
    ODCode code = result ? result.code : ODCodeUnknown;
    NSString *message = result ? result.message : @"无返回";
    ODLogEntry *entry = [[ODLogEntry alloc] initWithTimestamp:[NSDate date]
                                                    requestID:requestID
                                                   capability:capability ?: @""
                                                       status:status
                                                         code:code
                                                   durationMs:durationMs
                                                      message:message ?: @""];
    [_lock lock];
    [_entries addObject:entry];
    [self trimLocked];
    BOOL shouldLog = _consoleEnabled;
    [_lock unlock];

    if (shouldLog) {
        NSLog(@"[ODLog] %@", [[self class] formattedLineForEntry:entry]);
    }
}

- (NSArray<ODLogEntry *> *)entries {
    [_lock lock];
    NSArray<ODLogEntry *> *copy = [_entries copy];
    [_lock unlock];
    return copy;
}

- (void)clear {
    [_lock lock];
    [_entries removeAllObjects];
    [_lock unlock];
}

+ (NSString *)formattedLineForEntry:(ODLogEntry *)entry {
    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    return [NSString stringWithFormat:@"%@ req=%@ cap=%@ status=%ld code=%ld %.1fms %@",
                                      [formatter stringFromDate:entry.timestamp],
                                      entry.requestID ?: @"-",
                                      entry.capability,
                                      (long)entry.status,
                                      (long)entry.code,
                                      entry.durationMs,
                                      entry.message];
}

@end
