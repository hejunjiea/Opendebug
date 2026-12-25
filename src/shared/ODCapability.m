#import "ODCapability.h"

#import <CoreFoundation/CoreFoundation.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 描述对象

@interface ODCapabilityDescriptor ()
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, readwrite) ODRisk risk;
@property (nonatomic, copy, readwrite) NSString *summary;
@property (nonatomic, copy, readwrite) NSString *schemaJSON;
@property (nonatomic, copy, readwrite) NSDictionary<NSString *, id> *schema;
@property (nonatomic, readwrite) ODCapabilityHandler handler;
@property (nonatomic, copy, readwrite) NSString *sourceFile;
@property (nonatomic, readwrite) NSInteger sourceLine;
- (instancetype)initWithName:(NSString *)name
                        risk:(ODRisk)risk
                     summary:(NSString *)summary
                  schemaJSON:(NSString *)schemaJSON
                      schema:(NSDictionary<NSString *, id> *)schema
                     handler:(ODCapabilityHandler)handler
                      source:(NSString *)sourceFile
                        line:(NSInteger)sourceLine;
@end

@implementation ODCapabilityDescriptor

- (instancetype)initWithName:(NSString *)name
                        risk:(ODRisk)risk
                     summary:(NSString *)summary
                  schemaJSON:(NSString *)schemaJSON
                      schema:(NSDictionary<NSString *, id> *)schema
                     handler:(ODCapabilityHandler)handler
                      source:(NSString *)sourceFile
                        line:(NSInteger)sourceLine {
    self = [super init];
    if (self) {
        _name = [name copy];
        _risk = risk;
        _summary = [summary copy];
        _schemaJSON = [schemaJSON copy];
        _schema = [schema copy];
        _handler = handler;
        _sourceFile = [sourceFile copy];
        _sourceLine = sourceLine;
    }
    return self;
}

@end

@interface ODLegacyDescriptor ()
@property (nonatomic, copy, readwrite) NSString *command;
@property (nonatomic, readwrite) ODLegacyParser parser;
@property (nonatomic, copy, readwrite) NSString *sourceFile;
@property (nonatomic, readwrite) NSInteger sourceLine;
- (instancetype)initWithCommand:(NSString *)command
                         parser:(ODLegacyParser)parser
                         source:(NSString *)sourceFile
                           line:(NSInteger)sourceLine;
@end

@implementation ODLegacyDescriptor

- (instancetype)initWithCommand:(NSString *)command
                         parser:(ODLegacyParser)parser
                         source:(NSString *)sourceFile
                           line:(NSInteger)sourceLine {
    self = [super init];
    if (self) {
        _command = [command copy];
        _parser = parser;
        _sourceFile = [sourceFile copy];
        _sourceLine = sourceLine;
    }
    return self;
}

@end

#pragma mark - 结构与参数校验

static BOOL ODFail(NSString * _Nullable * _Nullable error, NSString *message) {
    if (error) {
        *error = message;
    }
    return NO;
}

static BOOL ODIsKnownJSONTypeName(id typeName) {
    if (![typeName isKindOfClass:[NSString class]]) {
        return NO;
    }
    static NSSet<NSString *> *known;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        known = [NSSet setWithArray:@[@"object", @"array", @"string", @"number",
                                      @"integer", @"boolean", @"null"]];
    });
    return [known containsObject:typeName];
}

static BOOL ODValidateSchemaShape(id schema,
                                  NSString *path,
                                  NSString * _Nullable * _Nullable error) {
    if (![schema isKindOfClass:[NSDictionary class]]) {
        return ODFail(error, [NSString stringWithFormat:@"参数结构 %@ 必须是 JSON 对象", path]);
    }
    NSDictionary *dict = schema;
    id type = dict[@"type"];
    if (type) {
        if ([type isKindOfClass:[NSString class]]) {
            if (!ODIsKnownJSONTypeName(type)) {
                return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.type 的值非法", path]);
            }
        } else if ([type isKindOfClass:[NSArray class]]) {
            NSArray *types = type;
            if (types.count == 0) {
                return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.type 不能为空数组", path]);
            }
            for (id item in types) {
                if (!ODIsKnownJSONTypeName(item)) {
                    return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.type 含非法类型", path]);
                }
            }
        } else {
            return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.type 格式非法", path]);
        }
    }

    id properties = dict[@"properties"];
    if (properties) {
        if (![properties isKindOfClass:[NSDictionary class]]) {
            return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.properties 必须是对象", path]);
        }
        for (id key in (NSDictionary *)properties) {
            if (![key isKindOfClass:[NSString class]]) {
                return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.properties 的键必须是字符串", path]);
            }
            NSString *childPath = [path stringByAppendingFormat:@".%@", key];
            if (!ODValidateSchemaShape(((NSDictionary *)properties)[key], childPath, error)) {
                return NO;
            }
        }
    }

    id required = dict[@"required"];
    if (required) {
        if (![required isKindOfClass:[NSArray class]]) {
            return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.required 必须是数组", path]);
        }
        for (id item in (NSArray *)required) {
            if (![item isKindOfClass:[NSString class]] || ((NSString *)item).length == 0) {
                return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.required 只能包含非空字符串", path]);
            }
        }
    }

    id items = dict[@"items"];
    if (items && !ODValidateSchemaShape(items, [path stringByAppendingString:@"[]"], error)) {
        return NO;
    }

    id additional = dict[@"additionalProperties"];
    if (additional && ![additional isKindOfClass:[NSNumber class]]
            && ![additional isKindOfClass:[NSDictionary class]]) {
        return ODFail(error, [NSString stringWithFormat:@"参数结构 %@.additionalProperties 格式非法", path]);
    }
    return YES;
}

static BOOL ODSchemaRootIsObject(NSDictionary<NSString *, id> *schema) {
    id type = schema[@"type"];
    if ([type isKindOfClass:[NSString class]]) {
        return [type isEqualToString:@"object"];
    }
    if ([type isKindOfClass:[NSArray class]]) {
        return [(NSArray *)type containsObject:@"object"];
    }
    return NO;
}

static BOOL ODIsBooleanNumber(NSNumber *value) {
    return CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static BOOL ODValueMatchesType(id value, NSString *type) {
    if ([type isEqualToString:@"object"]) {
        return [value isKindOfClass:[NSDictionary class]];
    }
    if ([type isEqualToString:@"array"]) {
        return [value isKindOfClass:[NSArray class]];
    }
    if ([type isEqualToString:@"string"]) {
        return [value isKindOfClass:[NSString class]];
    }
    if ([type isEqualToString:@"number"]) {
        return [value isKindOfClass:[NSNumber class]] && !ODIsBooleanNumber(value);
    }
    if ([type isEqualToString:@"integer"]) {
        if (![value isKindOfClass:[NSNumber class]] || ODIsBooleanNumber(value)) {
            return NO;
        }
        double number = [(NSNumber *)value doubleValue];
        return isfinite(number) && number == trunc(number);
    }
    if ([type isEqualToString:@"boolean"]) {
        return [value isKindOfClass:[NSNumber class]] && ODIsBooleanNumber(value);
    }
    if ([type isEqualToString:@"null"]) {
        return value == (id)[NSNull null];
    }
    return NO;
}

static NSString *ODJoinPath(NSString *path, NSString *component) {
    return path.length ? [path stringByAppendingFormat:@".%@", component] : component;
}

static NSString *ODDisplayPath(NSString *path) {
    return path.length ? path : @"<根>";
}

static BOOL ODValidateValue(id value,
                           id schemaObject,
                           NSString *path,
                           NSString * _Nullable * _Nullable error) {
    if (![schemaObject isKindOfClass:[NSDictionary class]]) {
        return YES;
    }
    NSDictionary *schema = schemaObject;
    id typeSpec = schema[@"type"];
    if (typeSpec) {
        NSArray<NSString *> *types = nil;
        if ([typeSpec isKindOfClass:[NSString class]]) {
            types = @[typeSpec];
        } else if ([typeSpec isKindOfClass:[NSArray class]]) {
            types = typeSpec;
        }
        if (types.count > 0) {
            BOOL matched = NO;
            for (NSString *type in types) {
                if (ODValueMatchesType(value, type)) {
                    matched = YES;
                    break;
                }
            }
            if (!matched) {
                return ODFail(error, [NSString stringWithFormat:@"参数 %@ 的类型不符合要求", ODDisplayPath(path)]);
            }
        }
    }

    if ([value isKindOfClass:[NSDictionary class]]) {
        NSDictionary<NSString *, id> *dictionary = value;
        id required = schema[@"required"];
        if ([required isKindOfClass:[NSArray class]]) {
            for (id key in (NSArray *)required) {
                if ([key isKindOfClass:[NSString class]] && dictionary[key] == nil) {
                    return ODFail(error, [NSString stringWithFormat:@"缺少必填参数 %@",
                                          ODJoinPath(path, key)]);
                }
            }
        }
        id properties = schema[@"properties"];
        NSDictionary *propertySchemas = [properties isKindOfClass:[NSDictionary class]] ? properties : nil;
        if (propertySchemas) {
            for (NSString *key in propertySchemas) {
                id propertyValue = dictionary[key];
                if (propertyValue) {
                    if (!ODValidateValue(propertyValue, propertySchemas[key],
                                         ODJoinPath(path, key), error)) {
                        return NO;
                    }
                }
            }
        }
        id additional = schema[@"additionalProperties"];
        if ([additional isKindOfClass:[NSNumber class]] && ![(NSNumber *)additional boolValue]) {
            for (NSString *key in dictionary) {
                if (propertySchemas[key] == nil) {
                    return ODFail(error, [NSString stringWithFormat:@"未知参数 %@",
                                          ODJoinPath(path, key)]);
                }
            }
        } else if ([additional isKindOfClass:[NSDictionary class]]) {
            for (NSString *key in dictionary) {
                if (propertySchemas[key] == nil) {
                    if (!ODValidateValue(dictionary[key], additional, ODJoinPath(path, key), error)) {
                        return NO;
                    }
                }
            }
        }
    } else if ([value isKindOfClass:[NSArray class]]) {
        id itemSchema = schema[@"items"];
        if (itemSchema) {
            NSArray *array = value;
            for (NSUInteger index = 0; index < array.count; index++) {
                NSString *childPath = [path stringByAppendingFormat:@"[%lu]",
                                       (unsigned long)index];
                if (!ODValidateValue(array[index], itemSchema, childPath, error)) {
                    return NO;
                }
            }
        }
    }
    return YES;
}

static NSString *ODRiskName(ODRisk risk) {
    switch (risk) {
        case ODRiskView: return @"view";
        case ODRiskControl: return @"control";
        case ODRiskSystem: return @"system";
    }
    return @"unknown";
}

#pragma mark - 注册表

@interface ODCapabilityRegistry ()
@property (nonatomic, strong) NSMutableArray<ODCapabilityDescriptor *> *capabilityList;
@property (nonatomic, strong) NSMutableArray<ODLegacyDescriptor *> *legacyList;
@property (nonatomic, strong) NSMutableArray<NSDictionary<NSString *, id> *> *errorList;
- (void)registerCapabilityNamed:(NSString *)name
                           risk:(ODRisk)risk
                        summary:(NSString *)summary
                     schemaJSON:(NSString *)schemaJSON
                        handler:(ODCapabilityHandler _Nullable)handler
                         source:(NSString *)sourceFile
                           line:(NSInteger)sourceLine;
- (void)registerLegacyCommand:(NSString *)command
                       parser:(ODLegacyParser _Nullable)parser
                       source:(NSString *)sourceFile
                         line:(NSInteger)sourceLine;
@end

@implementation ODCapabilityRegistry

+ (instancetype)sharedRegistry {
    static ODCapabilityRegistry *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[self alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _capabilityList = [NSMutableArray array];
        _legacyList = [NSMutableArray array];
        _errorList = [NSMutableArray array];
    }
    return self;
}

- (void)recordErrorKind:(NSString *)kind
                   name:(NSString *)name
                message:(NSString *)message
                 source:(NSString *)sourceFile
                   line:(NSInteger)sourceLine {
    [_errorList addObject:@{
        @"kind": kind,
        @"name": name ?: @"",
        @"message": message,
        @"file": sourceFile ?: @"?",
        @"line": @(sourceLine),
    }];
}

- (void)registerCapabilityNamed:(NSString *)name
                           risk:(ODRisk)risk
                        summary:(NSString *)summary
                     schemaJSON:(NSString *)schemaJSON
                        handler:(ODCapabilityHandler _Nullable)handler
                         source:(NSString *)sourceFile
                           line:(NSInteger)sourceLine {
    @synchronized (self) {
        if (![name isKindOfClass:[NSString class]] || name.length == 0) {
            [self recordErrorKind:@"capability" name:@"" message:@"工具名称为空"
                           source:sourceFile line:sourceLine];
            return;
        }
        if (risk < ODRiskView || risk > ODRiskSystem) {
            [self recordErrorKind:@"capability" name:name message:@"权限类别越界"
                           source:sourceFile line:sourceLine];
            return;
        }
        if (![summary isKindOfClass:[NSString class]]
                || [summary stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
            [self recordErrorKind:@"capability" name:name message:@"中文说明为空"
                           source:sourceFile line:sourceLine];
            return;
        }
        if (handler == NULL) {
            [self recordErrorKind:@"capability" name:name message:@"处理函数为空"
                           source:sourceFile line:sourceLine];
            return;
        }
        if (![schemaJSON isKindOfClass:[NSString class]] || schemaJSON.length == 0) {
            [self recordErrorKind:@"capability" name:name message:@"参数结构为空"
                           source:sourceFile line:sourceLine];
            return;
        }
        NSData *schemaData = [schemaJSON dataUsingEncoding:NSUTF8StringEncoding];
        NSError *jsonError = nil;
        id parsed = schemaData ? [NSJSONSerialization JSONObjectWithData:schemaData
                                                                 options:0
                                                                   error:&jsonError] : nil;
        if (![parsed isKindOfClass:[NSDictionary class]]) {
            NSString *message = jsonError
                ? [NSString stringWithFormat:@"参数结构不是合法 JSON 对象：%@", jsonError.localizedDescription]
                : @"参数结构不是合法 JSON 对象";
            [self recordErrorKind:@"capability" name:name message:message
                           source:sourceFile line:sourceLine];
            return;
        }
        if (!ODSchemaRootIsObject(parsed)) {
            [self recordErrorKind:@"capability" name:name
                          message:@"参数结构根类型必须是 object"
                           source:sourceFile line:sourceLine];
            return;
        }
        NSString *shapeError = nil;
        if (!ODValidateSchemaShape(parsed, @"$", &shapeError)) {
            [self recordErrorKind:@"capability" name:name
                          message:shapeError ?: @"参数结构非法"
                           source:sourceFile line:sourceLine];
            return;
        }
        for (ODCapabilityDescriptor *existing in _capabilityList) {
            if ([existing.name isEqualToString:name]) {
                [self recordErrorKind:@"capability" name:name
                              message:[NSString stringWithFormat:@"工具名重复（首次登记 %@:%ld）",
                                       existing.sourceFile, (long)existing.sourceLine]
                               source:sourceFile line:sourceLine];
                return;
            }
        }
        ODCapabilityDescriptor *descriptor =
            [[ODCapabilityDescriptor alloc] initWithName:name
                                                    risk:risk
                                                 summary:summary
                                              schemaJSON:schemaJSON
                                                  schema:parsed
                                                 handler:handler
                                                  source:sourceFile ?: @"?"
                                                    line:sourceLine];
        [_capabilityList addObject:descriptor];
    }
}

- (void)registerLegacyCommand:(NSString *)command
                       parser:(ODLegacyParser _Nullable)parser
                       source:(NSString *)sourceFile
                         line:(NSInteger)sourceLine {
    @synchronized (self) {
        if (![command isKindOfClass:[NSString class]] || command.length == 0) {
            [self recordErrorKind:@"legacy" name:@"" message:@"旧命令为空"
                           source:sourceFile line:sourceLine];
            return;
        }
        if (parser == NULL) {
            [self recordErrorKind:@"legacy" name:command message:@"旧命令解析函数为空"
                           source:sourceFile line:sourceLine];
            return;
        }
        for (ODLegacyDescriptor *existing in _legacyList) {
            if ([existing.command isEqualToString:command]) {
                [self recordErrorKind:@"legacy" name:command
                              message:[NSString stringWithFormat:@"旧命令重复（首次登记 %@:%ld）",
                                       existing.sourceFile, (long)existing.sourceLine]
                               source:sourceFile line:sourceLine];
                return;
            }
        }
        ODLegacyDescriptor *descriptor =
            [[ODLegacyDescriptor alloc] initWithCommand:command
                                                 parser:parser
                                                 source:sourceFile ?: @"?"
                                                   line:sourceLine];
        [_legacyList addObject:descriptor];
    }
}

+ (NSArray<ODCapabilityDescriptor *> *)capabilities {
    ODCapabilityRegistry *registry = [self sharedRegistry];
    @synchronized (registry) {
        return [registry.capabilityList sortedArrayUsingComparator:
                ^NSComparisonResult(ODCapabilityDescriptor *left, ODCapabilityDescriptor *right) {
                    return [left.name compare:right.name];
                }];
    }
}

+ (nullable ODCapabilityDescriptor *)capabilityNamed:(NSString *)name {
    if (name.length == 0) {
        return nil;
    }
    ODCapabilityRegistry *registry = [self sharedRegistry];
    @synchronized (registry) {
        for (ODCapabilityDescriptor *descriptor in registry.capabilityList) {
            if ([descriptor.name isEqualToString:name]) {
                return descriptor;
            }
        }
    }
    return nil;
}

+ (NSArray<ODLegacyDescriptor *> *)legacyCommands {
    ODCapabilityRegistry *registry = [self sharedRegistry];
    @synchronized (registry) {
        return [registry.legacyList sortedArrayUsingComparator:
                ^NSComparisonResult(ODLegacyDescriptor *left, ODLegacyDescriptor *right) {
                    return [left.command compare:right.command];
                }];
    }
}

+ (nullable ODLegacyDescriptor *)legacyCommandNamed:(NSString *)command {
    if (command.length == 0) {
        return nil;
    }
    ODCapabilityRegistry *registry = [self sharedRegistry];
    @synchronized (registry) {
        for (ODLegacyDescriptor *descriptor in registry.legacyList) {
            if ([descriptor.command isEqualToString:command]) {
                return descriptor;
            }
        }
    }
    return nil;
}

+ (NSArray<NSDictionary<NSString *, id> *> *)registrationErrors {
    ODCapabilityRegistry *registry = [self sharedRegistry];
    @synchronized (registry) {
        return [registry.errorList copy];
    }
}

+ (NSArray<NSDictionary<NSString *, id> *> *)capabilitiesJSON {
    NSMutableArray<NSDictionary<NSString *, id> *> *result = [NSMutableArray array];
    for (ODCapabilityDescriptor *descriptor in [self capabilities]) {
        [result addObject:@{
            @"name": descriptor.name,
            @"risk": ODRiskName(descriptor.risk),
            @"summary": descriptor.summary,
            @"schema": descriptor.schema,
        }];
    }
    return result;
}

+ (BOOL)validateParams:(NSDictionary<NSString *, id> *)params
    forCapabilityNamed:(NSString *)name
                 error:(NSString * _Nullable * _Nullable)errorMessage {
    ODCapabilityDescriptor *descriptor = [self capabilityNamed:name];
    if (!descriptor) {
        return ODFail(errorMessage, [NSString stringWithFormat:@"未登记的能力：%@", name ?: @""]);
    }
    return [self validateParams:params againstSchema:descriptor.schema error:errorMessage];
}

+ (BOOL)validateParams:(NSDictionary<NSString *, id> *)params
        againstSchema:(NSDictionary<NSString *, id> *)schema
                error:(NSString * _Nullable * _Nullable)errorMessage {
    if (![params isKindOfClass:[NSDictionary class]]) {
        return ODFail(errorMessage, @"参数必须是对象");
    }
    if (![schema isKindOfClass:[NSDictionary class]]) {
        return ODFail(errorMessage, @"参数结构必须是对象");
    }
    return ODValidateValue(params, schema, @"", errorMessage);
}

@end

void ODCapabilityRegister(NSString *name,
                          ODRisk risk,
                          NSString *summary,
                          NSString *schemaJSON,
                          ODCapabilityHandler _Nullable handler,
                          const char *file,
                          int line) {
    @autoreleasepool {
        [[ODCapabilityRegistry sharedRegistry] registerCapabilityNamed:name
                                                                  risk:risk
                                                               summary:summary
                                                            schemaJSON:schemaJSON
                                                               handler:handler
                                                                source:file ? [NSString stringWithUTF8String:file] : @"?"
                                                                  line:line];
    }
}

void ODLegacyRegister(NSString *command,
                      ODLegacyParser _Nullable parser,
                      const char *file,
                      int line) {
    @autoreleasepool {
        [[ODCapabilityRegistry sharedRegistry] registerLegacyCommand:command
                                                               parser:parser
                                                               source:file ? [NSString stringWithUTF8String:file] : @"?"
                                                                 line:line];
    }
}

NS_ASSUME_NONNULL_END
