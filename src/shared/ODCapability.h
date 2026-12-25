#import <Foundation/Foundation.h>
#import "ODResult.h"

NS_ASSUME_NONNULL_BEGIN

@class ODRequest;

/// 三档权限，对应设置页“查看手机 / 操作手机 / 系统管理”。
typedef NS_ENUM(NSInteger, ODRisk) {
    ODRiskView = 0,
    ODRiskControl,
    ODRiskSystem,
};

#define OD_RISK_VIEW ODRiskView
#define OD_RISK_CONTROL ODRiskControl
#define OD_RISK_SYSTEM ODRiskSystem

typedef ODResult * _Nonnull (*ODCapabilityHandler)(NSDictionary<NSString *, id> *params,
                                                    ODRequest * _Nullable req);
typedef NSString * _Nullable (*ODLegacyParser)(NSArray<NSString *> *args,
                                               ODRequest * _Nullable req);

/// 一个能力的登记信息，由 OD_CAPABILITY 在加载时写入注册表。
@interface ODCapabilityDescriptor : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, readonly) ODRisk risk;
@property (nonatomic, copy, readonly) NSString *summary;
@property (nonatomic, copy, readonly) NSString *schemaJSON;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, id> *schema;
@property (nonatomic, readonly) ODCapabilityHandler handler;
@property (nonatomic, copy, readonly) NSString *sourceFile;
@property (nonatomic, readonly) NSInteger sourceLine;
@end

/// 旧文本命令的薄壳登记信息，由 OD_LEGACY 在加载时写入注册表。
@interface ODLegacyDescriptor : NSObject
@property (nonatomic, copy, readonly) NSString *command;
@property (nonatomic, readonly) ODLegacyParser parser;
@property (nonatomic, copy, readonly) NSString *sourceFile;
@property (nonatomic, readonly) NSInteger sourceLine;
@end

@interface ODCapabilityRegistry : NSObject

+ (instancetype)sharedRegistry;

+ (NSArray<ODCapabilityDescriptor *> *)capabilities;
+ (nullable ODCapabilityDescriptor *)capabilityNamed:(NSString *)name;
+ (NSArray<ODLegacyDescriptor *> *)legacyCommands;
+ (nullable ODLegacyDescriptor *)legacyCommandNamed:(NSString *)command;

/// 加载期间发现的问题（重复登记、空名称、空说明、处理函数为空、参数结构非法）。
/// 每条包含 kind、name、message、file、line；测试据此直接失败。
+ (NSArray<NSDictionary<NSString *, id> *> *)registrationErrors;

/// 能力清单的 JSON 形式，供 MCP tools/list、/health、设置页与帮助共用。
+ (NSArray<NSDictionary<NSString *, id> *> *)capabilitiesJSON;

+ (BOOL)validateParams:(NSDictionary<NSString *, id> *)params
    forCapabilityNamed:(NSString *)name
                 error:(NSString * _Nullable * _Nullable)errorMessage;
+ (BOOL)validateParams:(NSDictionary<NSString *, id> *)params
        againstSchema:(NSDictionary<NSString *, id> *)schema
                error:(NSString * _Nullable * _Nullable)errorMessage;

@end

/// 静态构造器调用的登记入口；功能文件只写 OD_CAPABILITY / OD_LEGACY。
FOUNDATION_EXPORT void ODCapabilityRegister(NSString *name,
                                            ODRisk risk,
                                            NSString *summary,
                                            NSString *schemaJSON,
                                            ODCapabilityHandler _Nullable handler,
                                            const char *file,
                                            int line);
FOUNDATION_EXPORT void ODLegacyRegister(NSString *command,
                                        ODLegacyParser _Nullable parser,
                                        const char *file,
                                        int line);

#define OD_SCHEMA(json) (json)

#define OD_CAPABILITY_CAT_INNER(a, b) a##b
#define OD_CAPABILITY_CAT(a, b) OD_CAPABILITY_CAT_INNER(a, b)

/// 一行登记一个能力；放在文件顶层、处理函数之后。
#define OD_CAPABILITY(tool, risk, desc, schema, handler)                              \
    static void OD_CAPABILITY_CAT(od_register_capability_, __LINE__)(void)            \
        __attribute__((constructor));                                                \
    static void OD_CAPABILITY_CAT(od_register_capability_, __LINE__)(void) {          \
        ODCapabilityRegister((tool), (risk), (desc), OD_SCHEMA(schema), (handler),    \
                             __FILE__, __LINE__);                                     \
    }

/// 可选：一行登记一个旧文本命令的薄壳。
#define OD_LEGACY(command, parser)                                                    \
    static void OD_CAPABILITY_CAT(od_register_legacy_, __LINE__)(void)                \
        __attribute__((constructor));                                                \
    static void OD_CAPABILITY_CAT(od_register_legacy_, __LINE__)(void) {              \
        ODLegacyRegister((command), (parser), __FILE__, __LINE__);                    \
    }

NS_ASSUME_NONNULL_END
