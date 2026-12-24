#import <Foundation/Foundation.h>
#import "TANReverseEvidence.h"
#import <dlfcn.h>
#import <uuid/uuid.h>
extern bool _dyld_get_shared_cache_uuid(uuid_t) __attribute__((weak_import));
extern const void *_dyld_get_shared_cache_range(size_t *) __attribute__((weak_import));

@interface TANVoidInvocationProbe : NSObject
- (void)probeVoidNoArguments;
@end

@implementation TANVoidInvocationProbe
- (void)probeVoidNoArguments {
}
@end

static void Require(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        Require(argc == 2, @"expected evidence directory");
        setenv("ODEBUG_RE_EVIDENCE_DIR", argv[1], 1);

        NSString *response = nil;
        NSString *rewritten = nil;
        TANREResult result = TANREHandleCommand(@"!re class NSObject", &response, &rewritten);
        Require(result == TANREResultRewrite, @"!re class is rewritten");
        Require([rewritten isEqualToString:@"!class NSObject"], @"class rewrite keeps argument");

        result = TANREHandleCommand(@"!re settings-image {}", &response, &rewritten);
        Require(result == TANREResultHandled && [response containsString:@"wrong-process"],
                @"settings-image route rejects a non-Preferences process");

        result = TANREHandleCommand(@"!re springboard-image {}", &response, &rewritten);
        Require(result == TANREResultHandled && [response containsString:@"wrong-process"],
                @"springboard-image route rejects a non-SpringBoard process");

        result = TANREHandleCommand(@"!re windowstate tojb", &response, &rewritten);
        Require(result == TANREResultHandled && [response containsString:@"odebug-window-state-v1"],
                @"windowstate route returns its versioned receipt without UIKit");

        result = TANREHandleCommand(@"!re ivars 0x1000 all layout", &response, &rewritten);
        Require(result == TANREResultRewrite, @"!re ivars is rewritten");
        Require([rewritten isEqualToString:@"!ivars 0x1000 all layout"],
                @"ivars rewrite keeps arguments");

        result = TANREHandleCommand(@"!re vc top", &response, &rewritten);
        Require(result == TANREResultRewrite, @"!re vc is rewritten");
        Require([rewritten isEqualToString:@"!vc top"], @"vc rewrite keeps argument");

        result = TANREHandleCommand(@"!re intercept FBScene setForeground:", &response, &rewritten);
        Require(result == TANREResultRewrite, @"!re intercept aliases hook");
        Require([rewritten isEqualToString:@"!hook FBScene setForeground:"],
                @"intercept rewrite preserves class and selector");

        result = TANREHandleCommand(@"!re trace add Demo setValue: --ttl 60", &response, &rewritten);
        Require(result == TANREResultRewrite, @"trace add aliases hook");
        Require([rewritten isEqualToString:@"!hook Demo setValue: --ttl 60"],
                @"trace add rewrite preserves arguments");

        result = TANREHandleCommand(@"!re trace remove Demo setValue:", &response, &rewritten);
        Require(result == TANREResultRewrite, @"trace remove aliases unhook");
        Require([rewritten isEqualToString:@"!unhook Demo setValue:"],
                @"trace remove rewrite preserves arguments");

        result = TANREHandleCommand(@"!re trace log 25", &response, &rewritten);
        Require(result == TANREResultRewrite, @"trace log aliases hook log");
        Require([rewritten isEqualToString:@"!hook log 25"], @"trace log keeps line count");

        result = TANREHandleCommand(@"!re trace clear", &response, &rewritten);
        Require(result == TANREResultRewrite, @"trace clear aliases hook clear");
        Require([rewritten isEqualToString:@"!hook clear"], @"trace clear maps to full restore");

        result = TANREHandleCommand(@"!re mem write 0x1000 0xff", &response, &rewritten);
        Require(result == TANREResultRewrite, @"!re mem write aliases !mem write");
        Require([rewritten isEqualToString:@"!mem write 0x1000 0xff"],
                @"memory write rewrite preserves address and byte");

        result = TANREHandleCommand(@"!re mem patch 0x1000 0x01", &response, &rewritten);
        Require(result == TANREResultRewrite, @"!re mem patch aliases reversible patch");
        Require([rewritten isEqualToString:@"!mem patch 0x1000 0x01"],
                @"memory patch rewrite preserves arguments");

        result = TANREHandleCommand(@"!re mem undo all", &response, &rewritten);
        Require(result == TANREResultRewrite, @"!re mem undo aliases ledger restore");
        Require([rewritten isEqualToString:@"!mem undo all"], @"memory undo keeps target");

        response = nil;
        result = TANREHandleCommand(@"!re classes NSObject", &response, &rewritten);
        Require(result == TANREResultHandled, @"!re classes is handled");
        Require([response containsString:@"NSObject"], @"classes output contains NSObject");

        response = nil;
        result = TANREHandleCommand(@"!re selector NSObject alloc", &response, &rewritten);
        Require(result == TANREResultHandled, @"!re selector is handled");
        Require([response containsString:@"found=yes"], @"class method selector is found");
        Require([response containsString:@"typeEncoding="], @"selector metadata includes type encoding");

        response = nil;
        result = TANREHandleCommand(@"!re selector NSObject init", &response, &rewritten);
        Require(result == TANREResultHandled, @"class-name instance selector is handled");
        Require([response containsString:@"found=yes"],
                @"class-name target must search instance methods");
        Require([response containsString:@"methodKind=instance"],
                @"instance-method lookup is identified explicitly");

        response = nil;
        result = TANREHandleCommand(@"!re selector -NSObject description",
                                    &response, &rewritten);
        Require(result == TANREResultHandled, @"explicit instance selector is handled");
        Require([response containsString:@"found=yes"],
                @"explicit instance lookup must find the instance method");
        Require([response containsString:@"requestedKind=instance"],
                @"explicit instance lookup is identified");
        Require([response containsString:@"methodKind=instance"],
                @"explicit instance lookup does not fall back to the class method");

        response = nil;
        result = TANREHandleCommand(@"!re selector +NSObject description",
                                    &response, &rewritten);
        Require(result == TANREResultHandled, @"explicit class selector is handled");
        Require([response containsString:@"found=yes"],
                @"explicit class lookup must find the class method");
        Require([response containsString:@"requestedKind=class"],
                @"explicit class lookup is identified");
        Require([response containsString:@"methodKind=class"],
                @"explicit class lookup does not select the instance method");

        response = nil;
        result = TANREHandleCommand(@"!re selector NSObject description",
                                    &response, &rewritten);
        Require(result == TANREResultHandled, @"default selector lookup is handled");
        Require([response containsString:@"requestedKind=auto"],
                @"default lookup reports its automatic mode");
        Require([response containsString:@"methodKind=instance"],
                @"default class-name lookup keeps instance-first behavior");

        response = nil;
        result = TANREHandleCommand(@"!re invoke0 NSObject isProxy",
                                    &response, &rewritten);
        Require(result == TANREResultHandled, @"!re invoke0 is handled");
        Require([response containsString:@"format=odebug-re-invoke0-v1"],
                @"scalar invocation output is versioned");
        Require([response containsString:@"found=yes"],
                @"scalar invocation resolves the receiver method");
        Require([response containsString:@"called=yes"],
                @"supported scalar return type is invoked");
        Require([response containsString:@"returnType=B"],
                @"BOOL return type is identified");
        Require([response containsString:@"boolValue=0"],
                @"BOOL false is distinguished from a nil object");

        TANVoidInvocationProbe *voidTarget =
            [[TANVoidInvocationProbe alloc] init];
        NSString *voidCommand = [NSString stringWithFormat:
            @"!re invoke0 %p probeVoidNoArguments", voidTarget];
        response = nil;
        result = TANREHandleCommand(voidCommand, &response, &rewritten);
        Require(result == TANREResultHandled, @"void invocation is handled");
        Require([response containsString:@"returnType=v"],
                @"void return type is identified");
        Require([response containsString:@"called=yes"],
                @"verified no-argument void method is invoked");
        Require([response containsString:@"returnValue=void"],
                @"void result is explicit");

        response = nil;
        result = TANREHandleCommand(@"!re selector NSString capitalizedString",
                                    &response, &rewritten);
        Require(result == TANREResultHandled, @"NSString instance selector is handled");
        Require([response containsString:@"found=yes"],
                @"inherited instance method is found for a class-name target");
        Require([response containsString:@"methodKind=instance"],
                @"inherited instance-method lookup is identified");

        response = nil;
        result = TANREHandleCommand(@"!re module", &response, &rewritten);
        Require(result == TANREResultHandled, @"!re module is handled");
        Require([response containsString:@"modules="], @"module output includes module count");

        NSString *binaryName = [NSProcessInfo processInfo].arguments.firstObject.lastPathComponent;
        NSString *addressCommand = [NSString stringWithFormat:@"!re addr %@ +0x1234", binaryName];
        response = nil;
        result = TANREHandleCommand(addressCommand, &response, &rewritten);
        Require(result == TANREResultHandled, @"!re addr is handled");
        Require([response containsString:@"idaOffset=0x1234"], @"offset conversion succeeds");

        response = nil;
        result = TANREHandleCommand(@"!re cache-symbol nope 0", &response, &rewritten);
        Require(result == TANREResultHandled && [response containsString:@"UUID 格式非法"],
                @"cache-symbol rejects malformed UUID");
        result = TANREHandleCommand(@"!re cache-symbol 00000000000000000000000000000000 -1", &response, &rewritten);
        Require([response containsString:@"offset 必须是无符号"], @"cache-symbol rejects negative offset");
        result = TANREHandleCommand(@"!re cache-symbol 00000000000000000000000000000000 0x1g", &response, &rewritten);
        Require([response containsString:@"offset 必须是无符号"], @"cache-symbol rejects trailing invalid offset text");
        result = TANREHandleCommand(@"!re cache-symbol 00000000000000000000000000000000 100000000000000000000000000000000000", &response, &rewritten);
        Require([response containsString:@"超出整数范围"], @"cache-symbol rejects overflowing offset");
        result = TANREHandleCommand(@"!re cache-symbol 00000000000000000000000000000000 0", &response, &rewritten);
        Require([response containsString:@"matched=no"] || [response containsString:@"unsupported:"],
                @"cache-symbol rejects wrong UUID or unavailable SPI");
        result = TANREHandleCommand(@"!re cache-symbol 00000000000000000000000000000000", &response, &rewritten);
        Require([response containsString:@"用法:"], @"cache-symbol requires both arguments");

        // 平台真实缓存作为外部样本，不复制命令的业务解析逻辑。
        if (_dyld_get_shared_cache_uuid && _dyld_get_shared_cache_range) {
            uuid_t uuid; size_t length = 0;
            const void *base = _dyld_get_shared_cache_range(&length);
            Require(_dyld_get_shared_cache_uuid(uuid) && base && length, @"real cache available");
            char uuidString[37]; uuid_unparse_lower(uuid, uuidString);
            uintptr_t sample = (uintptr_t)dlsym(RTLD_DEFAULT, "getpid");
            Require(sample >= (uintptr_t)base && sample - (uintptr_t)base < length, @"sample belongs to cache");
            unsigned long long off = sample - (uintptr_t)base;
            NSString *decimal = [NSString stringWithFormat:@"!re cache-symbol %s %llu", uuidString, off];
            TANREHandleCommand(decimal, &response, &rewritten);
            Require([response containsString:@"matched=yes"] && [response containsString:@"symbol="], @"real cache decimal lookup resolves");
            NSString *decimalResult = response;
            TANREHandleCommand([NSString stringWithFormat:@"!re cache-symbol %s 0x%llx", uuidString, off], &response, &rewritten);
            Require([response isEqual:decimalResult], @"hex and decimal offsets agree");
            TANREHandleCommand([NSString stringWithFormat:@"!re cache-symbol %s %zu", uuidString, length], &response, &rewritten);
            Require([response containsString:@"越界"], @"real range boundary rejects");
            TANREHandleCommand([NSString stringWithFormat:@"!re cache-symbol %s 0", uuidString], &response, &rewritten);
            Require([response containsString:@"unresolved:"], @"cache header without symbol is unresolved");
            fprintf(stdout, "cache-symbol real-cache positive and boundary checks passed\n");
        } else {
            fprintf(stdout, "cache-symbol positive unsupported on this host\n");
        }

        response = nil;
        result = TANREHandleCommand(@"!re frida Demo.dylib 0x9a204 -[Demo selector:]",
                                    &response, &rewritten);
        Require(result == TANREResultHandled, @"!re frida is handled");
        Require([response containsString:@"Interceptor.attach"], @"Frida template is generated");
        Require([response containsString:@"base.add(0x9a204)"], @"Frida template keeps IDA offset");

        response = nil;
        result = TANREHandleCommand(@"!re ui", &response, &rewritten);
        Require(result == TANREResultHandled, @"!re ui is handled");
        Require(response.length > 0, @"UI command returns an explicit result");

        TANREBeginCommand(@"!re evidence begin");
        response = nil;
        result = TANREHandleCommand(@"!re evidence begin unit-test", &response, &rewritten);
        Require(result == TANREResultHandled, @"evidence begin is handled");
        Require([response containsString:@"证据会话已开始"], @"evidence begin succeeds");
        NSString *path = TANREEvidenceCurrentPath();
        Require(path.length > 0, @"evidence path exists");

        TANREBeginCommand(@"!re evidence input title=Unit Test");
        response = nil;
        result = TANREHandleCommand(@"!re evidence input title=Unit Test", &response, &rewritten);
        Require(result == TANREResultHandled, @"evidence input is handled");
        Require([response containsString:@"input title=Unit Test"], @"evidence input succeeds");

        TANREBeginCommand(@"!re class NSObject");
        TANREAppendOutput(@"class-output");
        TANREBeginCommand(@"!re evidence end");
        response = nil;
        result = TANREHandleCommand(@"!re evidence end", &response, &rewritten);
        Require(result == TANREResultHandled, @"evidence end is handled");
        Require([response containsString:@"证据会话已结束"], @"evidence end succeeds");
        Require(TANREEvidenceCurrentPath() == nil, @"evidence path clears after end");

        NSData *data = [NSData dataWithContentsOfFile:path];
        Require(data.length > 0, @"evidence JSON exists");
        NSError *error = nil;
        NSDictionary *document = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
        Require(document != nil, [NSString stringWithFormat:@"evidence JSON parses: %@",
                                  error.localizedDescription]);
        Require([document[@"format"] isEqualToString:@"odebug-re-evidence-v1"],
                @"evidence format is versioned");
        Require([document[@"name"] isEqualToString:@"unit-test"], @"evidence name is preserved");
        Require([document[@"inputs"][@"title"] isEqualToString:@"Unit Test"],
                @"scenario input is recorded");
        Require([document[@"bootSessionID"] length] > 0, @"boot session is recorded");
        NSArray *records = document[@"records"];
        Require(records.count == 3, @"evidence records contain input, sampled command and end");
        Require([records[1][@"output"] containsString:@"class-output"],
                @"evidence record contains command output");

        response = nil;
        result = TANREHandleCommand(@"!re evidence stat", &response, &rewritten);
        Require(result == TANREResultHandled, @"evidence stat is handled");
        NSDictionary *statValue = [NSJSONSerialization
            JSONObjectWithData:[response dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:NULL];
        Require([statValue[@"size"] unsignedLongLongValue] == data.length,
                @"evidence stat reports the file size");

        response = nil;
        result = TANREHandleCommand(@"!re evidence read 0x0 64", &response, &rewritten);
        Require(result == TANREResultHandled, @"evidence read chunk is handled");
        NSDictionary *chunkValue = [NSJSONSerialization
            JSONObjectWithData:[response dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:NULL];
        NSData *chunk = [[NSData alloc]
            initWithBase64EncodedString:chunkValue[@"data"] options:0];
        Require([[data subdataWithRange:NSMakeRange(0, MIN((NSUInteger)64, data.length))]
                    isEqualToData:chunk],
                @"evidence chunk matches file prefix");

        // 回归：命令行长度参数常写成十六进制。读取器必须按完整长度返回字节，
        // 并让第二页从调用者给出的 offset 继续，不能把 0x20000 解析成 0 或 1。
        NSMutableData *pagingData = [NSMutableData dataWithLength:0x20101];
        uint8_t *pagingBytes = pagingData.mutableBytes;
        for (NSUInteger index = 0; index < pagingData.length; index++) {
            pagingBytes[index] = (uint8_t)(index & 0xff);
        }
        NSString *pagingPath =
            [@(argv[1]) stringByAppendingPathComponent:@"paging.bin"];
        Require([pagingData writeToFile:pagingPath atomically:YES],
                @"paging fixture is written");

        NSString *firstPageCommand = [NSString stringWithFormat:
            @"!re evidence read %@ 0x0 0x20000", pagingPath];
        response = nil;
        result = TANREHandleCommand(firstPageCommand, &response, &rewritten);
        Require(result == TANREResultHandled, @"hex-length evidence page is handled");
        NSDictionary *firstPageValue = [NSJSONSerialization
            JSONObjectWithData:[response dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:NULL];
        NSData *firstPage = [[NSData alloc]
            initWithBase64EncodedString:firstPageValue[@"data"] options:0];
        Require([firstPageValue[@"offset"] unsignedLongLongValue] == 0,
                @"first evidence page reports offset 0");
        Require([firstPageValue[@"length"] unsignedIntegerValue] == 0x20000,
                @"hex-length evidence page reports requested length");
        Require(firstPage.length == 0x20000,
                @"hex-length evidence page returns 128 KiB");
        Require([firstPage isEqualToData:
                    [pagingData subdataWithRange:NSMakeRange(0, 0x20000)]],
                @"first evidence page matches bytes");

        NSString *secondPageCommand = [NSString stringWithFormat:
            @"!re evidence read %@ 0x20000 0x101", pagingPath];
        response = nil;
        result = TANREHandleCommand(secondPageCommand, &response, &rewritten);
        Require(result == TANREResultHandled, @"second evidence page is handled");
        NSDictionary *secondPageValue = [NSJSONSerialization
            JSONObjectWithData:[response dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:NULL];
        NSData *secondPage = [[NSData alloc]
            initWithBase64EncodedString:secondPageValue[@"data"] options:0];
        Require([secondPageValue[@"offset"] unsignedLongLongValue] == 0x20000,
                @"second evidence page reports requested offset");
        Require([secondPageValue[@"length"] unsignedIntegerValue] == 0x101,
                @"second evidence page reports final length");
        Require([secondPageValue[@"eof"] boolValue],
                @"second evidence page marks EOF");
        Require([secondPage isEqualToData:
                    [pagingData subdataWithRange:NSMakeRange(0x20000, 0x101)]],
                @"second evidence page matches tail bytes");

        response = nil;
        result = TANREHandleCommand(@"!re evidence crash 3", &response, &rewritten);
        Require(result == TANREResultHandled, @"evidence crash scan is handled");
        NSDictionary *crashValue = [NSJSONSerialization
            JSONObjectWithData:[response dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:NULL];
        Require([crashValue[@"format"] isEqualToString:@"odebug-re-crash-evidence-v1"],
                @"crash evidence has versioned format");
    }
    puts("!re namespace tests passed");
    return 0;
}
