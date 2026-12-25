#import <Foundation/Foundation.h>

typedef int (*ODLayoutRebootFunction)(NSString **detail);

FOUNDATION_EXPORT NSArray<NSString *> *ODLayoutCacheFileNames(void);
FOUNDATION_EXPORT NSArray<NSString *> *ODLayoutCacheDirectories(NSString *jbroot);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ODLayoutStatus(NSArray<NSString *> *directories,
                                                               NSArray<NSString *> *fileNames);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ODLayoutClean(NSArray<NSString *> *directories,
                                                              NSArray<NSString *> *fileNames,
                                                              NSString *timestamp,
                                                              ODLayoutRebootFunction reboot);
