#import "ODByteLineBuffer.h"

#include <string.h>

@interface ODByteLineBuffer () {
    NSMutableData *_pending;
    BOOL _discardingOversizedLine;
}
@end

@implementation ODByteLineBuffer

- (instancetype)init {
    return [self initWithMaxLineBytes:65536];
}

- (instancetype)initWithMaxLineBytes:(NSUInteger)maxLineBytes {
    self = [super init];
    if (self) {
        _maxLineBytes = maxLineBytes;
        _pending = [[NSMutableData alloc] initWithCapacity:MIN(maxLineBytes, (NSUInteger)4096)];
    }
    return self;
}

- (NSUInteger)bufferedByteCount {
    return _pending.length;
}

- (NSArray<NSData *> *)appendBytes:(const void *)bytes length:(NSUInteger)length {
    NSMutableArray<NSData *> *frames = [NSMutableArray array];
    if (!bytes || length == 0 || _maxLineBytes == 0) return frames;
    const uint8_t *cursor = bytes;
    NSUInteger remaining = length;
    while (remaining > 0) {
        const uint8_t *newline = memchr(cursor, '\n', remaining);
        NSUInteger segmentLength = newline ? (NSUInteger)(newline - cursor) : remaining;
        if (_discardingOversizedLine) {
            if (!newline) return frames;
            _discardingOversizedLine = NO;
            cursor = newline + 1;
            remaining -= segmentLength + 1;
            continue;
        }
        if (segmentLength > _maxLineBytes - _pending.length) {
            [_pending setLength:0];
            _discardedLineCount++;
            if (!newline) {
                _discardingOversizedLine = YES;
                return frames;
            }
            cursor = newline + 1;
            remaining -= segmentLength + 1;
            continue;
        }
        if (segmentLength > 0) {
            [_pending appendBytes:cursor length:segmentLength];
        }
        if (!newline) return frames;
        [frames addObject:[_pending copy]];
        [_pending setLength:0];
        cursor = newline + 1;
        remaining -= segmentLength + 1;
    }
    return [frames copy];
}

@end
