#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import "../src/plugin/TANSettingsImageEvidence.m"


static void Require(BOOL ok, NSString *message) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        Require(argc == 4, @"expected two fixture paths and an output directory");
        NSString *output = @(argv[3]);
        NSString *original = [@(argv[1]) stringByStandardizingPath];
        NSString *candidate = @(argv[2]);
        NSDictionary *request = @{@"role": @"original", @"runID": @"host-original", @"deviceID": @"host-fixture"};
        NSData *json = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
        NSString *command = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
        Require([TANSettingsImageReceipt(command) containsString:@"wrong-process"], @"reject non-Preferences host");
        NSDictionary *receipt = TANSettingsCapture(request, @"host-boot");
        Require([receipt[@"error"] isEqual:@"expected-image-missing"], @"reject missing image");

        void *handle = dlopen(original.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        Require(handle != NULL, @"load original fixture");
        receipt = TANSettingsCapture(request, @"host-boot");
        NSDictionary *sample = receipt[@"imageSample"];
        Require([sample[@"complete"] isEqual:@YES], [receipt description]);
        Require([sample[@"PreferencesPID"] isEqual:@(getpid())], @"bind PID to real host");
        Require([sample[@"bootSessionID"] isEqual:@"host-boot"], @"bind boot session");
        NSUInteger matched = 0;
        for (NSDictionary *row in sample[@"images"]) {
            if ([row[@"path"] isEqual:original]) {
                matched++;
                Require([row[@"loadedPrefsSha256"] length] == 64, @"file SHA-256");
                Require([row[@"runtimeImageSha256"] length] == 64, @"mapped __TEXT SHA-256");
                Require(![row[@"runtimeImageSha256"] isEqual:row[@"loadedPrefsSha256"]], @"distinguish file and mapped bytes");
            }
        }
        Require(matched == 1, @"target appears once in complete inventory");
        NSData *originalJSON = [NSJSONSerialization dataWithJSONObject:receipt options:0 error:NULL];
        Require([originalJSON writeToFile:[output stringByAppendingPathComponent:@"original.json"]
                                      atomically:YES], @"save original host receipt");


        void *other = dlopen(candidate.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        Require(other != NULL, @"load candidate fixture");
        receipt = TANSettingsCapture(request, @"host-boot");
        Require([receipt[@"error"] isEqual:@"other-image-present"], @"reject co-loading");
        dlclose(other);
        dlclose(handle);
        other = dlopen(candidate.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        Require(other != NULL, @"load candidate in isolated fixture");
        receipt = TANSettingsCapture(@{@"role": @"candidate", @"runID": @"host-candidate",
            @"deviceID": @"host-fixture"}, @"host-boot");
        Require([receipt[@"imageSample"][@"complete"] isEqual:@YES], [receipt description]);
        Require([receipt[@"role"] isEqual:@"candidate"], @"bind candidate role");
        NSData *candidateJSON = [NSJSONSerialization dataWithJSONObject:receipt options:0 error:NULL];
        Require([candidateJSON writeToFile:[output stringByAppendingPathComponent:@"candidate.json"]
                                       atomically:YES], @"save candidate host receipt");

        dlclose(other);
        Require([TANSpringBoardImageReceipt(command) containsString:@"wrong-process"], @"reject non-SpringBoard host");
        NSDictionary *sb = TANSpringBoardCapture(request, @"host-boot");
        Require([sb[@"error"] isEqual:@"expected-image-missing"], @"reject missing SpringBoard role");
        NSString *sbMain = [output stringByAppendingPathComponent:@"TrollOpenJB.dylib"];
        NSString *sbOther = [output stringByAppendingPathComponent:@"TrollOpenJBReplica.dylib"];
        NSString *sbKeyboard = [output stringByAppendingPathComponent:@"TrollOpenKeyboardReplica.dylib"];
        void *sbHandle = dlopen(sbMain.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        Require(sbHandle != NULL, @"load original runtime fixture");
        sb = TANSpringBoardCapture(request, @"host-boot");
        NSDictionary *sbSample = sb[@"imageSample"];
        Require([sb[@"schema"] isEqual:@"odebug-springboard-image-identity-v1"], @"use distinct SpringBoard schema");
        Require([sbSample[@"SpringBoardPID"] isEqual:@(getpid())], @"bind real PID");
        Require([sbSample[@"complete"] isEqual:@YES] &&
                [sbSample[@"imageCount"] unsignedIntegerValue] == [sbSample[@"images"] count], @"complete inventory");
        NSArray *targetRows = [sbSample[@"images"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"path == %@", sbMain]];
        NSDictionary *mainImage = targetRows.firstObject;
        Require(targetRows.count == 1 && [mainImage[@"runtimeImageSha256"] length] == 64 &&
                [mainImage[@"loadedFileSha256"] length] == 64 && [mainImage[@"uuid"] length] == 36, @"runtime identity and disk digest");
        void *sbPeer = dlopen(sbKeyboard.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        Require(sbPeer != NULL, @"load opposite keyboard");
        Require([TANSpringBoardCapture(request, @"host-boot")[@"error"] isEqual:@"other-image-present"],
                @"reject opposite auxiliary module");
        dlclose(sbPeer);
        sbPeer = dlopen(sbOther.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        Require(sbPeer != NULL, @"load opposite main");
        Require([TANSpringBoardCapture(request, @"host-boot")[@"error"] isEqual:@"other-image-present"],
                @"reject opposite runtime");
        dlclose(sbHandle);
        sb = TANSpringBoardCapture(@{@"role": @"candidate", @"runID": @"host-candidate",
            @"deviceID": @"host-fixture"}, @"host-boot");
        Require([sb[@"role"] isEqual:@"candidate"] && [sb[@"imageSample"][@"complete"] isEqual:@YES],
                @"accept exclusive candidate runtime");
        dlclose(sbPeer);
        puts("F01 and F02 same-process collector tests passed");
    }
    return 0;
}
