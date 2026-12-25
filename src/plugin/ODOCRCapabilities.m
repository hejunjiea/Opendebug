// 批次4：屏幕识字与屏幕描述，仅通过共享注册表路由；OCR 推理始终在独立 worker 进程。
#import "ODCapability.h"
#import "ODAXSession.h"
#import "ODAppInfo.h"
#import "ODOCRService.h"
#import "ODOCRWorkerClient.h"
#import "ODScreenManager.h"
#import <dlfcn.h>

/// roothide 容器根（形如 /.jbroot-xxxx），从本插件 dylib 的实际路径提取；非 roothide 返回 nil。
static NSString *ODOCRJBRoot(void) {
    static NSString *cached;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Dl_info info;
        if (dladdr((const void *)&ODOCRJBRoot, &info) == 0 || info.dli_fname == NULL) return;
        NSString *path = [NSString stringWithUTF8String:info.dli_fname];
        NSRange range = [path rangeOfString:@"/.jbroot-"];
        if (range.location == NSNotFound) return;
        NSRange tail = [path rangeOfString:@"/" options:0 range:NSMakeRange(NSMaxRange(range), path.length - NSMaxRange(range))];
        if (tail.location == NSNotFound) return;
        cached = [path substringToIndex:tail.location];
    });
    return cached;
}

/// 依次在 roothide 容器、/var/jb（rootless）与根文件系统下查找首个存在的候选路径。
static NSString *ODOCRResolvePath(NSString *absolute, BOOL requireDirectory) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSString *jbroot = ODOCRJBRoot();
    if (jbroot.length) [candidates addObject:[jbroot stringByAppendingString:absolute]];
    [candidates addObject:[@"/var/jb" stringByAppendingString:absolute]];
    [candidates addObject:absolute];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *candidate in candidates) {
        BOOL isDirectory = NO;
        if ([fm fileExistsAtPath:candidate isDirectory:&isDirectory] && isDirectory == requireDirectory) return candidate;
    }
    return candidates.firstObject ?: absolute;
}

static ODOCRWorkerClient *ODOCRSharedWorker(void) {
    static ODOCRWorkerClient *client;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *worker = ODOCRResolvePath(@"/usr/libexec/odebug-ocr-worker", NO);
        NSString *resources = ODOCRResolvePath(@"/usr/share/opendebug/paddleocr", YES);
        client = [[ODOCRWorkerClient alloc] initWithWorkerPath:worker resources:resources];
    });
    return client;
}

static ODOCRCaptureProvider ODOCRCapture(void) {
    return ^NSDictionary<NSString *, id> *(NSString **error) {
        NSError *captureError = nil;
        NSDictionary *capture = ODScreenCaptureForOCR(&captureError);
        if (!capture && error) *error = captureError.localizedDescription ?: @"screen capture failed";
        return capture;
    };
}

static ODOCRWorkerProvider ODOCRWorker(void) {
    return ^NSDictionary<NSString *, id> *(NSDictionary<NSString *, id> *request, NSTimeInterval timeout,
                                           BOOL (^cancelled)(void), NSString **error) {
        return [ODOCRSharedWorker() sendRequest:request timeout:timeout cancelled:cancelled error:error];
    };
}

static ODResult *ODCap_ocr_screen(NSDictionary<NSString *, id> *p, ODRequest *r) {
    ODOCRService *service = [[ODOCRService alloc] initWithCaptureProvider:ODOCRCapture() workerProvider:ODOCRWorker()];
    return [service ocrScreenWithParams:p request:r];
}

static ODResult *ODCap_describe_screen(NSDictionary<NSString *, id> *p, ODRequest *r) {
    ODOCRService *service = [[ODOCRService alloc] initWithCaptureProvider:ODOCRCapture() workerProvider:ODOCRWorker()];
    return [service describeScreenWithParams:p
                                     request:r
                                   axSession:[ODAXSession sharedSession]
                           frontmostProvider:^NSDictionary<NSString *, id> *{
                               return ODAppFrontmostInfo();
                           }
                          screenshotProvider:^NSDictionary<NSString *, id> *(NSString **error) {
                              NSError *captureError = nil;
                              NSDictionary *payload = ODScreenCaptureJPEGPayload(&captureError);
                              if (!payload && error) *error = captureError.localizedDescription ?: @"screenshot capture failed";
                              return payload;
                          }];
}

OD_CAPABILITY(@"ocr_screen", OD_RISK_VIEW, @"识别屏幕文字，支持 Vision 与独立进程 PaddleOCR，失败不回退引擎",
    @"{\"type\":\"object\",\"properties\":{\"engine\":{\"type\":\"string\",\"enum\":[\"vision\",\"paddleocr\"]},\"languages\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"min_confidence\":{\"type\":\"number\"},\"region\":{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"},\"width\":{\"type\":\"number\"},\"height\":{\"type\":\"number\"}},\"required\":[\"x\",\"y\",\"width\",\"height\"]},\"fast\":{\"type\":\"boolean\"}}}", ODCap_ocr_screen)
OD_CAPABILITY(@"describe_screen", OD_RISK_VIEW, @"组合界面元素、识字与可选截图描述当前屏幕，显式标记降级来源",
    @"{\"type\":\"object\",\"properties\":{\"include_screenshot\":{\"type\":\"boolean\"},\"include_ocr\":{\"type\":\"boolean\"},\"engine\":{\"type\":\"string\",\"enum\":[\"vision\",\"paddleocr\"]},\"clickable_only\":{\"type\":\"boolean\"}}}", ODCap_describe_screen)
