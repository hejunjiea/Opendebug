#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Incremental, byte-oriented LF framing for console connections.
///
/// Network reads can end in the middle of any UTF-8 sequence. Keep raw bytes
/// until a complete newline-delimited frame is available; callers decode only
/// the completed frames. A line longer than maxLineBytes is discarded without
/// retaining it, and its bytes are skipped through the next LF.
@interface ODByteLineBuffer : NSObject

@property (nonatomic, readonly) NSUInteger maxLineBytes;
@property (nonatomic, readonly) NSUInteger bufferedByteCount;
@property (nonatomic, readonly) NSUInteger discardedLineCount;

- (instancetype)initWithMaxLineBytes:(NSUInteger)maxLineBytes NS_DESIGNATED_INITIALIZER;

/// Returns immutable frames (without the terminating LF) completed by this chunk.
- (NSArray<NSData *> *)appendBytes:(nullable const void *)bytes length:(NSUInteger)length;

@end

NS_ASSUME_NONNULL_END
