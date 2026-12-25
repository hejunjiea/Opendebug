#import <Foundation/Foundation.h>
#import "ODByteLineBuffer.h"
#include <string.h>

static NSUInteger gChecks = 0;

#define CHECK(condition, message) do { \
    gChecks++; \
    if (!(condition)) { \
        fprintf(stderr, "FAIL line %d (%s): %s\n", __LINE__, #condition, message); \
        return 1; \
    } \
} while (0)

static NSArray<NSData *> *FeedInChunks(ODByteLineBuffer *buffer, NSData *input,
                                       NSUInteger chunkSize) {
    NSMutableArray<NSData *> *output = [NSMutableArray array];
    const uint8_t *bytes = input.bytes;
    for (NSUInteger offset = 0; offset < input.length; offset += chunkSize) {
        NSUInteger length = MIN(chunkSize, input.length - offset);
        [output addObjectsFromArray:[buffer appendBytes:bytes + offset length:length]];
    }
    return output;
}

int main(void) {
    @autoreleasepool {
        // A multibyte UTF-8 code point and an ASCII command can share one
        // socket read. Splitting at every byte must produce identical data.
        NSString *unicodeLine = @"AUTH token !__rpc {\"op\":\"状态\",\"label\":\"👨‍👩‍👧‍👦\"}\n";
        NSData *unicodeBytes = [unicodeLine dataUsingEncoding:NSUTF8StringEncoding];
        ODByteLineBuffer *bytewise = [[ODByteLineBuffer alloc] initWithMaxLineBytes:1024];
        NSArray<NSData *> *frames = FeedInChunks(bytewise, unicodeBytes, 1);
        NSData *expectedUnicode = [[unicodeLine substringToIndex:unicodeLine.length - 1]
            dataUsingEncoding:NSUTF8StringEncoding];
        CHECK(frames.count == 1 && [frames[0] isEqualToData:
              expectedUnicode], "lost split UTF-8 line");
        CHECK(bytewise.bufferedByteCount == 0 && bytewise.discardedLineCount == 0, "leftover bytewise data");

        // An ASCII prefix used to let the old per-chunk UTF-8 decoder drop the
        // first half of a Chinese character and silently discard the entire
        // read, including the newline. Exercise offsets on both sides of 4096.
        NSMutableData *largeLine = [NSMutableData data];
        while (largeLine.length < 10000) {
            [largeLine appendData:[@"状态/状态发布/" dataUsingEncoding:NSUTF8StringEncoding]];
        }
        ODByteLineBuffer *large = [[ODByteLineBuffer alloc] initWithMaxLineBytes:65536];
        NSMutableData *terminated = [largeLine mutableCopy];
        [terminated appendBytes:"\n" length:1];
        frames = FeedInChunks(large, terminated, 4096);
        CHECK(frames.count == 1 && [frames[0] isEqualToData:largeLine], "lost line crossing 4096-byte reads");
        CHECK(large.bufferedByteCount == 0 && large.discardedLineCount == 0, "large line retained");

        // CRLF content keeps its CR; framing removes only LF. Multiple frames
        // and an empty frame from one packet, and an unterminated final frame.
        ODByteLineBuffer *multi = [[ODByteLineBuffer alloc] initWithMaxLineBytes:64];
        const char *multiInput = "first\r\n\nthird\nfourth";
        frames = [multi appendBytes:multiInput length:strlen(multiInput)];
        CHECK(frames.count == 3 && [frames[0] isEqualToData:[@"first\r" dataUsingEncoding:NSUTF8StringEncoding]]
              && frames[1].length == 0
              && [frames[2] isEqualToData:[@"third" dataUsingEncoding:NSUTF8StringEncoding]], "wrong multi-frame output");
        CHECK(multi.bufferedByteCount == 6, "unterminated frame not retained as bytes");
        frames = [multi appendBytes:"\n" length:1];
        CHECK(frames.count == 1 && [frames[0] isEqualToData:[@"fourth" dataUsingEncoding:NSUTF8StringEncoding]], "wrong final frame");

        // Raw invalid UTF-8 is a framing concern for the caller. It must pass
        // through unchanged and must not discard the following command.
        const uint8_t invalidThenCommand[] = {0xC3, '\n', 'o', 'k', '\n'};
        frames = [multi appendBytes:invalidThenCommand length:sizeof(invalidThenCommand)];
        CHECK(frames.count == 2 && frames[0].length == 1 && ((const uint8_t *)frames[0].bytes)[0] == 0xC3
              && [frames[1] isEqualToData:[@"ok" dataUsingEncoding:NSUTF8StringEncoding]], "raw invalid line not preserved");

        // Oversized frames are discarded through their LF. Exact-limit frames
        // remain valid; bytes after the discarded LF start a fresh line.
        ODByteLineBuffer *limited = [[ODByteLineBuffer alloc] initWithMaxLineBytes:8];
        frames = [limited appendBytes:"123456789" length:9];
        CHECK(frames.count == 0 && limited.bufferedByteCount == 0 && limited.discardedLineCount == 1, "oversize not dropped");
        [limited appendBytes:"more\nOK\n" length:8];
        CHECK(limited.discardedLineCount == 1 && limited.bufferedByteCount == 0, "discard state leaked past LF");
        frames = [limited appendBytes:"12345678\n123456789\nnext\n" length:24];
        CHECK(frames.count == 2 && [frames[0] isEqualToData:[@"12345678" dataUsingEncoding:NSUTF8StringEncoding]]
              && [frames[1] isEqualToData:[@"next" dataUsingEncoding:NSUTF8StringEncoding]], "wrong boundary frames");
        CHECK(limited.discardedLineCount == 2 && limited.bufferedByteCount == 0, "exact-limit handling wrong");
        frames = [limited appendBytes:NULL length:5];
        CHECK(frames.count == 0, "NULL input accepted");
        CHECK([[ODByteLineBuffer new] maxLineBytes] == 65536, "default framing limit changed");
    }
    fprintf(stdout, "字节行缓冲测试通过 (%lu 项断言)\n", (unsigned long)gChecks);
    return 0;
}
