#ifndef OD_LOG_EXPORT_H
#define OD_LOG_EXPORT_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const ODLogExportErrorDomain;
FOUNDATION_EXPORT NSString * const ODLogExportResponseKey;
FOUNDATION_EXPORT NSUInteger const ODLogExportDefaultMaxBytes;

typedef NS_ENUM(NSInteger, ODLogExportError) {
    ODLogExportErrorInvalidArgument = 1,
    ODLogExportErrorNotRegularFile = 2,
    ODLogExportErrorOpenFailed = 3,
    ODLogExportErrorReadFailed = 4,
    ODLogExportErrorWriteFailed = 5,
    ODLogExportErrorLinkedFile = 6,
};

/// The only three files the runtime log manager may read or truncate.
FOUNDATION_EXPORT NSArray<NSString *> *ODLogExportManagedNames(void);

/// Builds a deterministic, bounded UTF-8 diagnostic report from the tail of
/// each managed log. Missing logs are represented explicitly. Symlinks,
/// hardlinks and other non-regular entries are rejected without being opened
/// for reading or writing.
FOUNDATION_EXPORT NSString * _Nullable ODLogExportText(
    NSString *directory, NSUInteger maxBytes, NSDate *stamp, NSError * _Nullable * _Nullable error);

/// Truncates only existing, singly linked regular files in the managed
/// whitelist. Returns NO on the first unsafe or failed entry; counts describe
/// prior successful truncations. Missing logs count as success and are simply
/// skipped.
FOUNDATION_EXPORT BOOL ODLogExportClear(
    NSString *directory, NSUInteger * _Nullable cleared, unsigned long long * _Nullable released,
    NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
