#ifndef ODAppInfo_h
#define ODAppInfo_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Current frontmost application as @{@"bundleId": NSString, @"name": NSString}.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ODAppFrontmostInfo(void);

NS_ASSUME_NONNULL_END

#endif /* ODAppInfo_h */
