#import "ODStatusSnapshot.h"

#import <CoreFoundation/CoreFoundation.h>

NSString * const ODStatusPreferencesDomain = @"com.tanyou.opendebug.status";
NSString * const ODStatusSnapshotKey = @"snapshot";
NSString * const ODStatusHeartbeatKey = @"heartbeat";
const NSTimeInterval ODStatusFreshnessInterval = 15.0;

@implementation ODStatusSnapshot

- (instancetype)initWithUpdatedAt:(nullable NSDate *)updatedAt
                      capabilities:(NSArray<NSDictionary<NSString *, id> *> *)capabilities
                    operatorLoaded:(BOOL)operatorLoaded
                           version:(nullable NSString *)version {
    self = [super init];
    if (self) {
        _updatedAt = [updatedAt copy];
        _capabilities = [capabilities copy] ?: @[];
        _operatorLoaded = operatorLoaded;
        _version = [version copy];
    }
    return self;
}

+ (instancetype)snapshotWithUpdatedAt:(nullable NSDate *)updatedAt
                         capabilities:(NSArray<NSDictionary<NSString *, id> *> *)capabilities
                       operatorLoaded:(BOOL)operatorLoaded
                              version:(nullable NSString *)version {
    return [[self alloc] initWithUpdatedAt:updatedAt
                              capabilities:capabilities ?: @[]
                            operatorLoaded:operatorLoaded
                                   version:version];
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
    NSMutableDictionary<NSString *, id> *dictionary = [NSMutableDictionary dictionary];
    if (self.updatedAt) {
        dictionary[@"updated_at"] = @([self.updatedAt timeIntervalSince1970]);
    }
    dictionary[@"capabilities"] = self.capabilities ?: @[];
    dictionary[@"operator_loaded"] = @(self.operatorLoaded);
    if (self.version) {
        dictionary[@"version"] = self.version;
    }
    return [dictionary copy];
}

+ (nullable instancetype)snapshotFromDictionary:(NSDictionary<NSString *, id> *)dictionary {
    if (![dictionary isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDate *updatedAt = nil;
    id updated = dictionary[@"updated_at"];
    if ([updated isKindOfClass:[NSNumber class]]) {
        updatedAt = [NSDate dateWithTimeIntervalSince1970:[(NSNumber *)updated doubleValue]];
    }
    NSArray<NSDictionary<NSString *, id> *> *capabilities = @[];
    id rawCapabilities = dictionary[@"capabilities"];
    if ([rawCapabilities isKindOfClass:[NSArray class]]) {
        capabilities = (NSArray<NSDictionary<NSString *, id> *> *)rawCapabilities;
    }
    BOOL operatorLoaded = NO;
    id rawOperatorLoaded = dictionary[@"operator_loaded"];
    if ([rawOperatorLoaded isKindOfClass:[NSNumber class]]) {
        operatorLoaded = [(NSNumber *)rawOperatorLoaded boolValue];
    }
    NSString *version = nil;
    id rawVersion = dictionary[@"version"];
    if ([rawVersion isKindOfClass:[NSString class]]) {
        version = rawVersion;
    }
    return [[self alloc] initWithUpdatedAt:updatedAt
                              capabilities:capabilities
                            operatorLoaded:operatorLoaded
                                   version:version];
}

- (BOOL)isFreshAtDate:(NSDate *)now {
    if (!self.updatedAt) {
        return NO;
    }
    NSTimeInterval age = [now timeIntervalSinceDate:self.updatedAt];
    return age <= ODStatusFreshnessInterval && age >= -ODStatusFreshnessInterval;
}

- (ODStatusAvailability)availabilityAtDate:(NSDate *)now {
    if (![self isFreshAtDate:now]) {
        return ODStatusAvailabilityUnknown;
    }
    return self.operatorLoaded ? ODStatusAvailabilityRunning : ODStatusAvailabilityNotReady;
}

+ (NSString *)availabilityName:(ODStatusAvailability)availability {
    switch (availability) {
        case ODStatusAvailabilityRunning: return @"running";
        case ODStatusAvailabilityNotReady: return @"not_ready";
        case ODStatusAvailabilityUnknown: return @"unknown";
    }
    return @"unknown";
}

+ (NSArray<NSDictionary<NSString *, id> *> *)capabilityStatesForCapabilities:
    (NSArray<NSDictionary<NSString *, id> *> *)capabilities
                                                                      view:(BOOL)allowView
                                                                   control:(BOOL)allowControl
                                                                    system:(BOOL)allowSystem {
    NSMutableArray<NSDictionary<NSString *, id> *> *states = [NSMutableArray array];
    for (NSDictionary<NSString *, id> *capability in capabilities ?: @[]) {
        if (![capability isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *name = [capability[@"name"] isKindOfClass:[NSString class]]
            ? capability[@"name"]
            : @"";
        NSString *risk = [capability[@"risk"] isKindOfClass:[NSString class]]
            ? capability[@"risk"]
            : @"";
        BOOL available = YES;
        id rawAvailable = capability[@"available"];
        if ([rawAvailable isKindOfClass:[NSNumber class]]) {
            available = [(NSNumber *)rawAvailable boolValue];
        }
        NSString *state = @"unsupported";
        if (available) {
            if ([risk isEqualToString:@"view"]) {
                state = allowView ? @"enabled" : @"disabled";
            } else if ([risk isEqualToString:@"control"]) {
                state = allowControl ? @"enabled" : @"disabled";
            } else if ([risk isEqualToString:@"system"]) {
                state = allowSystem ? @"enabled" : @"disabled";
            }
        }
        [states addObject:@{@"name": name, @"risk": risk, @"state": state}];
    }
    return [states copy];
}

@end

static NSString *ODStatusJSONStringFromDictionary(NSDictionary<NSString *, id> *dictionary) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:dictionary ?: @{}
                                                   options:0
                                                     error:NULL];
    if (!data) {
        return nil;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

@implementation ODStatusStore

+ (BOOL)writeDictionary:(NSDictionary<NSString *, id> *)dictionary toDomain:(NSString *)domain {
    if (domain.length == 0 || ![dictionary isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSString *json = ODStatusJSONStringFromDictionary(dictionary);
    if (!json) {
        return NO;
    }
    CFStringRef domainRef = (__bridge CFStringRef)domain;
    CFPreferencesSetAppValue((__bridge CFPropertyListRef)json,
                             (__bridge CFStringRef)ODStatusSnapshotKey,
                             domainRef);
    NSNumber *heartbeat = nil;
    id rawUpdatedAt = dictionary[@"updated_at"];
    if ([rawUpdatedAt isKindOfClass:[NSNumber class]]) {
        heartbeat = rawUpdatedAt;
    } else {
        heartbeat = @([[NSDate date] timeIntervalSince1970]);
    }
    CFPreferencesSetAppValue((__bridge CFPropertyListRef)heartbeat,
                             (__bridge CFStringRef)ODStatusHeartbeatKey,
                             domainRef);
    return CFPreferencesAppSynchronize(domainRef);
}

+ (nullable NSDictionary<NSString *, id> *)readDictionaryFromDomain:(NSString *)domain {
    if (domain.length == 0) {
        return nil;
    }
    CFStringRef domainRef = (__bridge CFStringRef)domain;
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)ODStatusSnapshotKey, domainRef);
    if (!value) {
        return nil;
    }
    id object = CFBridgingRelease(value);
    NSData *data = nil;
    if ([object isKindOfClass:[NSString class]]) {
        data = [(NSString *)object dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([object isKindOfClass:[NSData class]]) {
        data = (NSData *)object;
    }
    if (!data) {
        return nil;
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    return (NSDictionary<NSString *, id> *)parsed;
}

+ (BOOL)writeSnapshot:(ODStatusSnapshot *)snapshot toDomain:(NSString *)domain {
    if (!snapshot) {
        return NO;
    }
    return [self writeDictionary:snapshot.dictionaryRepresentation toDomain:domain];
}

+ (nullable ODStatusSnapshot *)readSnapshotFromDomain:(NSString *)domain {
    NSDictionary<NSString *, id> *dictionary = [self readDictionaryFromDomain:domain];
    return dictionary ? [ODStatusSnapshot snapshotFromDictionary:dictionary] : nil;
}

+ (void)clearDomain:(NSString *)domain {
    if (domain.length == 0) {
        return;
    }
    CFStringRef domainRef = (__bridge CFStringRef)domain;
    CFPreferencesSetAppValue(CFSTR("null"),
                             (__bridge CFStringRef)ODStatusSnapshotKey,
                             domainRef);
    CFPreferencesSetAppValue((__bridge CFPropertyListRef)@0,
                             (__bridge CFStringRef)ODStatusHeartbeatKey,
                             domainRef);
    CFPreferencesAppSynchronize(domainRef);
}

@end
