// Host-only tests for ODDaemonFileService against a temporary directory on macOS.
#import <Foundation/Foundation.h>
#import "ODDaemonFileService.h"
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

NSString *gJbroot = nil;

static NSUInteger checks;
static void expect(BOOL condition, NSString *message) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

static NSDictionary *entryNamed(NSDictionary *result, NSString *name) {
    for (NSDictionary *entry in result[@"entries"]) {
        if ([entry[@"name"] isEqualToString:name]) return entry;
    }
    return nil;
}

int main(void) { @autoreleasepool {
    ODDaemonFileService *svc = [ODDaemonFileService sharedService];
    expect(svc == [ODDaemonFileService sharedService], @"sharedService is a singleton");
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"od-file-tests-%@", NSUUID.UUID.UUIDString]];
    NSError *fsError = nil;
    expect([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fsError], [NSString stringWithFormat:@"mkdir root: %@", fsError]);
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"sub"] withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions: @0755} error:NULL];
    NSString *helloPath = [root stringByAppendingPathComponent:@"hello.txt"];
    NSData *hello = [@"héllo world" dataUsingEncoding:NSUTF8StringEncoding];
    expect([hello writeToFile:helloPath atomically:YES], @"write hello fixture");
    chmod(helloPath.fileSystemRepresentation, 0644);
    NSString *binaryPath = [root stringByAppendingPathComponent:@"blob.bin"];
    const unsigned char blobBytes[4] = {0xFF, 0xFE, 0x00, 0x41};
    NSData *blob = [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)];
    expect([blob writeToFile:binaryPath atomically:YES], @"write blob fixture");
    NSString *innerPath = [[root stringByAppendingPathComponent:@"sub"] stringByAppendingPathComponent:@"inner.txt"];
    expect([@"inner" writeToFile:innerPath atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write inner fixture");
    NSString *linkPath = [root stringByAppendingPathComponent:@"link"];
    expect(symlink("hello.txt", linkPath.fileSystemRepresentation) == 0, @"create symlink fixture");
    NSString *emptyPath = [root stringByAppendingPathComponent:@"empty.txt"];
    expect([[NSData data] writeToFile:emptyPath atomically:YES], @"write empty fixture");
    NSMutableData *big = [NSMutableData dataWithLength:600u * 1024u];
    memset(big.mutableBytes, 'a', big.length);
    NSString *bigPath = [root stringByAppendingPathComponent:@"big.txt"];
    expect([big writeToFile:bigPath atomically:YES], @"write big fixture");

    NSString *err = nil;
    NSDictionary *r = nil;

    // ================= list_dir =================
    r = [svc listDirectoryAtPath:root error:&err];
    expect(r != nil && err == nil, [@"list root: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"path"] isEqual:root] && [r[@"resolved_path"] isEqual:root], @"list echoes path and resolved_path");
    expect([r[@"entries"] count] == 6, [NSString stringWithFormat:@"6 entries, got %lu", (unsigned long)[r[@"entries"] count]]);
    NSDictionary *helloEntry = entryNamed(r, @"hello.txt");
    expect(helloEntry != nil && [helloEntry[@"type"] isEqual:@"file"], @"hello.txt is file");
    expect([helloEntry[@"size"] longLongValue] == (long long)hello.length, @"hello size matches");
    expect([helloEntry[@"mode"] isEqual:@"644"], [@"hello mode 644: " stringByAppendingString:helloEntry[@"mode"] ?: @"nil"]);
    expect([helloEntry[@"mtime"] isKindOfClass:NSNumber.class] && [helloEntry[@"mtime"] longLongValue] > 1000000000, @"mtime epoch seconds");
    expect(helloEntry[@"symlink_target"] == nil, @"regular file has no symlink_target");
    NSDictionary *subEntry = entryNamed(r, @"sub");
    expect(subEntry != nil && [subEntry[@"type"] isEqual:@"directory"] && [subEntry[@"mode"] isEqual:@"755"], [NSString stringWithFormat:@"sub entry: %@", subEntry]);
    NSDictionary *linkEntry = entryNamed(r, @"link");
    expect(linkEntry != nil && [linkEntry[@"type"] isEqual:@"symlink"], @"link is symlink");
    expect([linkEntry[@"symlink_target"] isEqual:@"hello.txt"], [@"symlink_target: " stringByAppendingString:linkEntry[@"symlink_target"] ?: @"nil"]);
    expect([linkEntry[@"size"] longLongValue] == 9, @"symlink lstat size is target length");
    NSArray *names = [r[@"entries"] valueForKey:@"name"];
    expect([names isEqual:[names sortedArrayUsingSelector:@selector(localizedStandardCompare:)]], @"entries sorted by localizedStandardCompare");

    err = nil;
    r = [svc listDirectoryAtPath:@"" error:&err];
    expect(r == nil && [err isEqual:@"path is required"], @"empty path rejected");
    err = nil;
    NSString *missing = [root stringByAppendingPathComponent:@"nope"];
    r = [svc listDirectoryAtPath:missing error:&err];
    expect(r == nil && [err isEqual:[NSString stringWithFormat:@"No such file or directory: %@", missing]], [@"missing dir error: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    r = [svc listDirectoryAtPath:helloPath error:&err];
    expect(r == nil && [err isEqual:@"path is not a directory; use read_file"], [@"list file error: " stringByAppendingString:err ?: @"nil"]);

    // ================= read_file =================
    err = nil;
    r = [svc readFileAtPath:helloPath maxBytes:0 binary:NO error:&err];
    expect(r != nil && err == nil, [@"read hello: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"encoding"] isEqual:@"utf8"] && [r[@"content"] isEqual:@"héllo world"], [NSString stringWithFormat:@"hello utf8: %@", r]);
    expect([r[@"size"] longLongValue] == (long long)hello.length && [r[@"truncated"] isEqual:@NO], @"hello size and not truncated");
    expect([r[@"hint"] isEqual:@""] && [r[@"path"] isEqual:helloPath] && [r[@"resolved_path"] isEqual:helloPath], @"hello path/hint fields");

    r = [svc readFileAtPath:helloPath maxBytes:4 binary:NO error:&err];
    expect(r != nil && [r[@"truncated"] isEqual:@YES] && [r[@"size"] longLongValue] == 4, @"max_bytes 4 truncates");
    expect([r[@"encoding"] isEqual:@"utf8"] && [r[@"content"] isEqual:@"hél"], [NSString stringWithFormat:@"4-byte utf8 prefix: %@", r[@"content"]]);
    expect([r[@"hint"] containsString:@"输出已截断"], @"truncation hint present");

    r = [svc readFileAtPath:helloPath maxBytes:2 binary:NO error:&err];
    expect(r != nil && [r[@"encoding"] isEqual:@"base64"] && [r[@"size"] longLongValue] == 2, [NSString stringWithFormat:@"split utf8 falls back to base64: %@", r]);
    expect([r[@"content"] isEqual:[[hello subdataWithRange:NSMakeRange(0, 2)] base64EncodedStringWithOptions:0]], @"base64 covers the exact first 2 bytes");

    r = [svc readFileAtPath:binaryPath maxBytes:0 binary:NO error:&err];
    expect(r != nil && [r[@"encoding"] isEqual:@"base64"] && [r[@"size"] longLongValue] == 4, [NSString stringWithFormat:@"binary auto base64: %@", r]);
    expect([r[@"content"] isEqual:[blob base64EncodedStringWithOptions:0]], @"binary base64 content matches");
    r = [svc readFileAtPath:helloPath maxBytes:0 binary:YES error:&err];
    expect(r != nil && [r[@"encoding"] isEqual:@"base64"] && [r[@"content"] isEqual:[hello base64EncodedStringWithOptions:0]], @"binary:YES forces base64");

    r = [svc readFileAtPath:emptyPath maxBytes:0 binary:NO error:&err];
    expect(r != nil && [r[@"encoding"] isEqual:@"utf8"] && [r[@"size"] longLongValue] == 0 && [r[@"content"] isEqual:@""] && [r[@"truncated"] isEqual:@NO], [NSString stringWithFormat:@"empty file: %@", r]);

    r = [svc readFileAtPath:bigPath maxBytes:0 binary:NO error:&err];
    expect(r != nil && [r[@"size"] longLongValue] == 512u * 1024u && [r[@"truncated"] isEqual:@YES], [NSString stringWithFormat:@"default cap 512 KiB: %@", r[@"size"]]);
    expect([r[@"content"] length] == 512u * 1024u, @"default cap content length");
    r = [svc readFileAtPath:bigPath maxBytes:NSUIntegerMax binary:NO error:&err];
    expect(r != nil && [r[@"size"] longLongValue] == 600u * 1024u && [r[@"truncated"] isEqual:@NO], @"huge max_bytes clamps to 4 MiB hard cap and reads whole 600 KiB file");

    err = nil;
    r = [svc readFileAtPath:@"" maxBytes:0 binary:NO error:&err];
    expect(r == nil && [err isEqual:@"path is required"], @"read empty path rejected");
    err = nil;
    r = [svc readFileAtPath:missing maxBytes:0 binary:NO error:&err];
    expect(r == nil && [err isEqual:[NSString stringWithFormat:@"No such file or directory: %@", missing]], [@"read missing error: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    r = [svc readFileAtPath:root maxBytes:0 binary:NO error:&err];
    expect(r == nil && [err isEqual:@"path is a directory; use list_dir"], [@"read directory error: " stringByAppendingString:err ?: @"nil"]);

    // ================= write_file =================
    NSString *outPath = [root stringByAppendingPathComponent:@"out.txt"];
    NSString *utf8Text = @"写入 UTF-8 ✓";
    r = [svc writeFileAtPath:outPath content:utf8Text encoding:nil error:&err];
    expect(r != nil && err == nil, [@"write utf8: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"bytes_written"] longLongValue] == (long long)[utf8Text lengthOfBytesUsingEncoding:NSUTF8StringEncoding], @"utf8 bytes_written");
    expect([r[@"path"] isEqual:outPath] && [r[@"resolved_path"] isEqual:outPath], @"write echoes paths");
    expect([[NSString stringWithContentsOfFile:outPath encoding:NSUTF8StringEncoding error:NULL] isEqual:utf8Text], @"utf8 content on disk");

    r = [svc writeFileAtPath:outPath content:@"short" encoding:@"utf8" error:&err];
    expect(r != nil && [r[@"bytes_written"] longLongValue] == 5, @"explicit utf8 encoding accepted");
    expect([[NSString stringWithContentsOfFile:outPath encoding:NSUTF8StringEncoding error:NULL] isEqual:@"short"], @"overwrite replaces previous content");

    NSString *binaryOut = [root stringByAppendingPathComponent:@"written.bin"];
    NSString *b64 = [blob base64EncodedStringWithOptions:0];
    NSString *spaced = [NSString stringWithFormat:@"  %@\n%@  \n", [b64 substringToIndex:4], [b64 substringFromIndex:4]];
    r = [svc writeFileAtPath:binaryOut content:spaced encoding:@"base64" error:&err];
    expect(r != nil && [r[@"bytes_written"] longLongValue] == 4, [NSString stringWithFormat:@"base64 write: %@ err=%@", r, err]);
    NSData *written = [NSData dataWithContentsOfFile:binaryOut];
    expect(written.length == 4 && memcmp(written.bytes, blobBytes, 4) == 0, @"base64 whitespace ignored and bytes exact");

    NSString *emptyOut = [root stringByAppendingPathComponent:@"zero.bin"];
    r = [svc writeFileAtPath:emptyOut content:@"" encoding:nil error:&err];
    expect(r != nil && [r[@"bytes_written"] longLongValue] == 0 && [fm fileExistsAtPath:emptyOut], @"empty content creates empty file");

    err = nil;
    r = [svc writeFileAtPath:@"" content:@"x" encoding:nil error:&err];
    expect(r == nil && [err isEqual:@"path is required"], @"write empty path rejected");
    err = nil;
    r = [svc writeFileAtPath:binaryOut content:@"@@@" encoding:@"base64" error:&err];
    expect(r == nil && [err isEqual:@"content is not valid base64"], [@"invalid base64: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    r = [svc writeFileAtPath:binaryOut content:@"deadbeef" encoding:@"hex" error:&err];
    expect(r == nil && [err isEqual:@"encoding must be utf8 or base64"], [@"unknown encoding: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    NSString *noParent = [[root stringByAppendingPathComponent:@"no-such-dir"] stringByAppendingPathComponent:@"x.txt"];
    r = [svc writeFileAtPath:noParent content:@"x" encoding:nil error:&err];
    expect(r == nil && [err hasPrefix:@"Cannot write file:"], [@"missing parent dir: " stringByAppendingString:err ?: @"nil"]);

    [fm removeItemAtPath:root error:NULL];
    printf("test_daemon_file_service: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
