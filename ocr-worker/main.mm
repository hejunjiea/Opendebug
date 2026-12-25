#import "PaddleOCR.h"
#import "VisionOCR.h"
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <poll.h>
#include <signal.h>
#include <unistd.h>
#include <mach/mach.h>
#include <thread>
#include <chrono>
#include <stdexcept>

// Isolated OCR worker for OpenDebug. Both engines run only here, never inside SpringBoard:
//   {"engine":"paddleocr", ...}  PP-OCRv5 mobile via ONNX Runtime (CPU only)
//   {"engine":"vision", ...}     Apple Vision framework
// Framing: 4-byte big-endian length + UTF-8 JSON on stdin/stdout. Exits after 60 s idle or on
// EOF so model memory is released. A physical-footprint watchdog bounds misbehaving runs.

static bool transfer(int fd, void *bytes, size_t length, bool writing) {
    auto *p = (uint8_t *)bytes;
    while (length) {
        pollfd f{fd, (short)(writing ? POLLOUT : POLLIN), 0};
        int ready;
        do { ready = poll(&f, 1, 60000); } while (ready < 0 && errno == EINTR);
        if (ready <= 0) return false; // Idle shutdown releases both model sessions.
        ssize_t n = writing ? write(fd, p, length) : read(fd, p, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n; length -= n;
    }
    return true;
}

static NSDictionary *dispatchRequest(NSDictionary *request, NSString *resources, PaddleOCR *__strong *paddle, VisionOCR *__strong *vision) {
    NSString *engine = request[@"engine"];
    if (!engine) engine = @"paddleocr";
    if (![engine isKindOfClass:NSString.class]) return @{@"error": @"invalid OCR engine"};
    if ([engine isEqualToString:@"paddleocr"]) {
        if (!*paddle) *paddle = [[PaddleOCR alloc] initWithResourceDirectory:resources];
        return [*paddle recognize:request];
    }
    if ([engine isEqualToString:@"vision"]) {
        if (!*vision) *vision = [[VisionOCR alloc] init];
        return [*vision recognize:request];
    }
    return @{@"error": [NSString stringWithFormat:@"unsupported OCR engine: %@", engine]};
}

int main(int argc, char **argv) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        if (argc != 3 || strcmp(argv[1], "--resources")) return 64;
        NSString *resources = @(argv[2]);
        // Bounds peak physical footprint even if an allocator/operator misbehaves.
        std::thread([] {
            while (true) {
                task_vm_info_data_t info{}; mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
                if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS &&
                    info.phys_footprint > 512ULL * 1024 * 1024) _exit(75);
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            }
        }).detach();
        PaddleOCR *paddle = nil;
        VisionOCR *vision = nil;
        while (true) {
            @autoreleasepool {
                uint32_t length;
                if (!transfer(STDIN_FILENO, &length, sizeof(length), false)) break;
                length = ntohl(length);
                if (!length || length > 32 * 1024 * 1024) return 65;
                NSMutableData *data = [NSMutableData dataWithLength:length];
                if (!transfer(STDIN_FILENO, data.mutableBytes, length, false)) break;
                NSDictionary *response;
                try {
                    @try {
                        id request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                        if (![request isKindOfClass:NSDictionary.class]) throw std::runtime_error("invalid request");
                        response = dispatchRequest(request, resources, &paddle, &vision);
                    } @catch (NSException *e) {
                        response = @{@"error": [@"OCR worker: " stringByAppendingString:e.reason ?: e.name]};
                        paddle = nil; vision = nil;
                    }
                } catch (const std::exception &e) {
                    response = @{@"error": [NSString stringWithFormat:@"OCR worker: %s", e.what()]};
                    paddle = nil; vision = nil;
                }
                if (![response isKindOfClass:NSDictionary.class]) response = @{@"error": @"OCR worker returned an invalid response"};
                NSData *out = [NSJSONSerialization dataWithJSONObject:response options:0 error:nil];
                if (!out || out.length > 1024 * 1024) return 65;
                length = htonl((uint32_t)out.length);
                if (!transfer(STDOUT_FILENO, &length, sizeof(length), true) ||
                    !transfer(STDOUT_FILENO, (void *)out.bytes, out.length, true)) break;
            }
        }
    }
    return 0;
}
