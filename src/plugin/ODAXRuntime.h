#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Backend calls may originate off-main. Implementations return JSON-compatible nodes.
@protocol ODAXBackend <NSObject>
- (BOOL)activate:(NSString * _Nullable * _Nullable)error;
/// nil + error = unavailable/unknown/partial. @[] + nil = confirmed empty tree.
/// depth is measured from the application root (0); clamped to 64.
- (nullable NSArray<NSDictionary *> *)elementsWithMaxDepth:(NSUInteger)depth
                                                   error:(NSString * _Nullable * _Nullable)error;
/// Releases this instance's activation lease, preserving pre-existing user settings.
- (void)restore;
- (NSDictionary *)diagnostics;
@end

/// Dynamic iOS AXRuntime adapter. No UIKit link/import or local-view fallback.
/// Use one instance per upper-layer AX session manager, or sharedRuntime.
@interface ODAXRuntime : NSObject <ODAXBackend>
+ (instancetype)sharedRuntime;
@end

NS_ASSUME_NONNULL_END
