#import "ODDaemonInstallService.h"
#import "ODDaemonProcessRunner.h"
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <string.h>

static const NSTimeInterval kODInstallProcessTimeout = 180.0;
static const NSUInteger kODInstallMaxOutputBytes = 512u * 1024u;

static NSString *ODInstallTrimmedDetail(id output, NSString *fallback) {
    NSString *text = [output isKindOfClass:[NSString class]] ? [(NSString *)output stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    if (text.length == 0) return fallback ?: @"unknown error";
    if (text.length > 4000) text = [text substringFromIndex:text.length - 4000];
    return text;
}

BOOL ODInstallPackageIDIsSafe(NSString *packageID) {
    if (![packageID isKindOfClass:[NSString class]]) return NO;
    NSData *utf8 = [packageID dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8 || utf8.length < 1 || utf8.length > 128) return NO;
    const char *bytes = packageID.UTF8String;
    if (!bytes) return NO;
    for (NSUInteger i = 0; i < utf8.length; i++) {
        unsigned char c = (unsigned char)bytes[i];
        BOOL alnum = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
        if (i == 0) {
            if (!alnum) return NO;
        } else if (!(alnum || c == '+' || c == '-' || c == '.')) {
            return NO;
        }
    }
    return YES;
}

#pragma mark - LSApplicationWorkspace (private, dlopen + NSInvocation)

/// 仅在真正需要 IPA 安装/应用卸载时才加载；加载失败返回 nil。
static id ODInstallWorkspace(void) {
    static Class workspaceClass = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *candidates = @[
            @"/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices",
            @"/System/Library/PrivateFrameworks/CoreServices.framework/CoreServices",
        ];
        for (NSString *candidate in candidates) {
            dlopen(candidate.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
        }
        workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    });
    if (!workspaceClass) return nil;
    id (*sendObject)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return sendObject((id)workspaceClass, sel_registerName("defaultWorkspace"));
}

static NSDictionary<NSString *, id> * _Nullable ODInstallIPAWithWorkspace(NSString *resolvedPath, NSString * _Nullable * _Nullable error) {
    if (error) *error = nil;
    __block BOOL ok = NO;
    __block NSString *message = nil;
    dispatch_block_t block = ^{
        id workspace = ODInstallWorkspace();
        if (!workspace) {
            message = @"LSApplicationWorkspace not available";
            return;
        }
        SEL installSelector = sel_registerName("installApplication:withOptions:error:");
        if (![workspace respondsToSelector:installSelector]) {
            message = @"installApplication:withOptions:error: not available";
            return;
        }
        NSMethodSignature *signature = [workspace methodSignatureForSelector:installSelector];
        if (!signature) {
            message = @"installApplication signature unavailable";
            return;
        }
        for (NSDictionary<NSString *, id> *options in @[@{@"PackageType": @"Customer"}, @{}]) {
            NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
            invocation.target = workspace;
            invocation.selector = installSelector;
            NSURL *url = [NSURL fileURLWithPath:resolvedPath];
            NSDictionary<NSString *, id> *opts = options;
            __autoreleasing NSError *installError = nil;
            [invocation setArgument:&url atIndex:2];
            [invocation setArgument:&opts atIndex:3];
            [invocation setArgument:&installError atIndex:4];
            [invocation invoke];
            BOOL result = NO;
            if (strcmp(signature.methodReturnType, @encode(BOOL)) == 0) {
                [invocation getReturnValue:&result];
            }
            if (result) {
                ok = YES;
                return;
            }
            if (installError) message = [NSString stringWithFormat:@"Install failed: %@", installError.localizedDescription ?: @"unknown error"];
            else message = [NSString stringWithFormat:@"installApplication returned NO (options: %@)", options];
        }
    };
    if ([NSThread isMainThread]) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
    if (!ok) {
        if (error) *error = message ?: @"Install failed";
        return nil;
    }
    return @{@"package_kind": @"app package", @"resolved_path": resolvedPath, @"installer": @"LSApplicationWorkspace"};
}

static BOOL ODInstallCheckApplicationInstalled(NSString *bundleId) {
    __block BOOL installed = NO;
    dispatch_block_t block = ^{
        id workspace = ODInstallWorkspace();
        if (!workspace) return;
        SEL selector = sel_registerName("isApplicationInstalled:");
        if (![workspace respondsToSelector:selector]) return;
        installed = ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, selector, bundleId);
    };
    if ([NSThread isMainThread]) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
    return installed;
}

static BOOL ODInstallUninstallApplicationWithWorkspace(NSString *bundleId, NSString * _Nullable * _Nullable error) {
    __block BOOL ok = NO;
    __block NSString *message = nil;
    dispatch_block_t block = ^{
        id workspace = ODInstallWorkspace();
        if (!workspace) {
            message = @"LSApplicationWorkspace not available";
            return;
        }
        SEL uninstallSelector = sel_registerName("uninstallApplication:withOptions:");
        if (![workspace respondsToSelector:uninstallSelector]) {
            message = @"No uninstall method available";
            return;
        }
        NSMethodSignature *signature = [workspace methodSignatureForSelector:uninstallSelector];
        if (!signature) {
            message = @"uninstallApplication signature unavailable";
            return;
        }
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
        invocation.target = workspace;
        invocation.selector = uninstallSelector;
        NSString *identifier = bundleId;
        NSDictionary<NSString *, id> *options = @{};
        [invocation setArgument:&identifier atIndex:2];
        [invocation setArgument:&options atIndex:3];
        [invocation invoke];
        BOOL result = NO;
        if (strcmp(signature.methodReturnType, @encode(BOOL)) == 0) {
            [invocation getReturnValue:&result];
        }
        if (result) {
            ok = YES;
            return;
        }
        message = @"uninstallApplication returned NO";
    };
    if ([NSThread isMainThread]) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
    if (!ok && error) *error = message ?: @"uninstallApplication returned NO";
    return ok;
}

@implementation ODDaemonInstallService

+ (instancetype)sharedService {
    static ODDaemonInstallService *service = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        service = [[ODDaemonInstallService alloc] init];
        service.schedulesSpringBoardRestart = YES;
    });
    return service;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _schedulesSpringBoardRestart = YES;
        _restartDelay = 0.8;
        _uninstallPollTimeout = 10.0;
        _uninstallPollInterval = 0.25;
    }
    return self;
}

#pragma mark - Helpers

- (NSDictionary<NSString *, id> * _Nullable)runExecutable:(NSString *)executable
                                                arguments:(NSArray<NSString *> *)arguments
                                                  timeout:(NSTimeInterval)timeout
                                                 maxBytes:(NSUInteger)maxBytes
                                                    error:(NSString * _Nullable * _Nullable)error {
    if (self.processRunner) return self.processRunner(executable, arguments, timeout, maxBytes, error);
    return ODRunProcess(executable, arguments, ODJailbreakEnvironment(), YES, timeout, maxBytes, nil, error);
}

- (NSString *)resolvedDpkgPath {
    return self.dpkgPath.length ? self.dpkgPath : ODResolvedJailbreakPath(@"/usr/bin/dpkg");
}

- (NSString *)resolvedKillallPath {
    if (self.killallPath.length) return self.killallPath;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *candidate in @[@"/usr/bin/killall", @"/bin/killall"]) {
        NSString *resolved = ODResolvedJailbreakPath(candidate);
        if ([fm isExecutableFileAtPath:resolved]) return resolved;
    }
    return ODResolvedJailbreakPath(@"/usr/bin/killall");
}

- (NSString *)resolvedIPAInstallerPath {
    if (self.ipaInstallerPath.length) return self.ipaInstallerPath;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *candidate in @[@"/usr/bin/appinst", @"/usr/bin/ipainstaller"]) {
        NSString *resolved = ODResolvedJailbreakPath(candidate);
        if ([fm isExecutableFileAtPath:resolved]) return resolved;
    }
    return nil;
}

- (BOOL)scheduleSpringBoardRestartAfter:(NSString *)context error:(NSString * _Nullable * _Nullable)error {
    if (!self.schedulesSpringBoardRestart) return YES;
    NSString *killall = [self resolvedKillallPath];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:killall]) {
        if (error) *error = [NSString stringWithFormat:@"%@ but SpringBoard restart could not be scheduled: killall not found", context];
        return NO;
    }
    NSTimeInterval delay = self.restartDelay > 0 ? self.restartDelay : 0.8;
    void (^scheduler)(NSTimeInterval, NSString *) = self.restartScheduler;
    if (scheduler) {
        scheduler(delay, killall);
        return YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *ignored = nil;
        ODRunProcess(killall, @[@"-9", @"SpringBoard"], ODJailbreakEnvironment(), YES, 5.0, 16u * 1024u, nil, &ignored);
    });
    return YES;
}

#pragma mark - Install

- (NSDictionary<NSString *, id> * _Nullable)installPackageAtPath:(NSString *)path error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        if (error) *error = @"path is required";
        return nil;
    }
    if (!path.isAbsolutePath) {
        if (error) *error = [NSString stringWithFormat:@"path must be absolute: %@", path];
        return nil;
    }
    NSString *resolved = ODResolvedJailbreakPath(path);
    BOOL isDir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:resolved isDirectory:&isDir]) {
        if (error) *error = [NSString stringWithFormat:@"File not found: %@", path];
        return nil;
    }
    if (isDir) {
        if (error) *error = [NSString stringWithFormat:@"path is a directory: %@", path];
        return nil;
    }
    NSString *extension = path.pathExtension.lowercaseString ?: @"";
    if ([extension isEqualToString:@"deb"]) return [self installDebAtResolvedPath:resolved originalPath:path error:error];
    if ([extension isEqualToString:@"ipa"] || [extension isEqualToString:@"tipa"]) return [self installIPAAtResolvedPath:resolved originalPath:path error:error];
    if (error) *error = [NSString stringWithFormat:@"Unsupported package type: .%@ (expected .deb, .ipa or .tipa)", extension];
    return nil;
}

- (NSDictionary<NSString *, id> * _Nullable)installDebAtResolvedPath:(NSString *)resolved originalPath:(NSString *)originalPath error:(NSString * _Nullable * _Nullable)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dpkg = [self resolvedDpkgPath];
    if (![fm isExecutableFileAtPath:dpkg]) {
        if (error) *error = [NSString stringWithFormat:@"dpkg is not installed or not executable: %@", dpkg];
        return nil;
    }
    NSString *staging = self.stagingDirectory.length ? self.stagingDirectory : @"/var/tmp";
    NSString *staged = [staging stringByAppendingPathComponent:[NSString stringWithFormat:@"odebug-dpkg-%@.deb", NSUUID.UUID.UUIDString]];
    NSError *copyError = nil;
    if (![fm copyItemAtPath:resolved toPath:staged error:&copyError]) {
        if (error) *error = [NSString stringWithFormat:@"Cannot stage DEB package: %@", copyError.localizedDescription ?: @"copy failed"];
        return nil;
    }
    NSString *runError = nil;
    NSDictionary<NSString *, id> *run = [self runExecutable:dpkg arguments:@[@"-i", staged] timeout:kODInstallProcessTimeout maxBytes:kODInstallMaxOutputBytes error:&runError];
    [fm removeItemAtPath:staged error:NULL];
    if (!run) {
        if (error) *error = [NSString stringWithFormat:@"dpkg install failed: %@", runError ?: @"launch failed"];
        return nil;
    }
    if ([run[@"timed_out"] boolValue]) {
        if (error) *error = [NSString stringWithFormat:@"dpkg install timed out after %.0f seconds", kODInstallProcessTimeout];
        return nil;
    }
    int exitCode = [run[@"exit_code"] isKindOfClass:[NSNumber class]] ? [run[@"exit_code"] intValue] : -1;
    if (exitCode != 0) {
        if (error) *error = [NSString stringWithFormat:@"dpkg install failed: %@",
                             ODInstallTrimmedDetail(run[@"output"], [NSString stringWithFormat:@"exit status %d", exitCode])];
        return nil;
    }
    if (![self scheduleSpringBoardRestartAfter:@"DEB package installed" error:error]) return nil;
    return @{@"package_kind": @"DEB package", @"path": originalPath, @"resolved_path": resolved, @"installer": dpkg};
}

- (NSDictionary<NSString *, id> * _Nullable)installIPAAtResolvedPath:(NSString *)resolved originalPath:(NSString *)originalPath error:(NSString * _Nullable * _Nullable)error {
    NSString *installer = [self resolvedIPAInstallerPath];
    if (installer.length && [[NSFileManager defaultManager] isExecutableFileAtPath:installer]) {
        NSString *runError = nil;
        NSDictionary<NSString *, id> *run = [self runExecutable:installer arguments:@[resolved] timeout:kODInstallProcessTimeout maxBytes:kODInstallMaxOutputBytes error:&runError];
        if (!run) {
            if (error) *error = [NSString stringWithFormat:@"App package installation failed: %@", runError ?: @"launch failed"];
            return nil;
        }
        if ([run[@"timed_out"] boolValue]) {
            if (error) *error = [NSString stringWithFormat:@"App package installation timed out after %.0f seconds", kODInstallProcessTimeout];
            return nil;
        }
        int exitCode = [run[@"exit_code"] isKindOfClass:[NSNumber class]] ? [run[@"exit_code"] intValue] : -1;
        if (exitCode != 0) {
            if (error) *error = [NSString stringWithFormat:@"App package installation failed: %@",
                                 ODInstallTrimmedDetail(run[@"output"], [NSString stringWithFormat:@"exit status %d", exitCode])];
            return nil;
        }
        return @{@"package_kind": @"app package", @"path": originalPath, @"resolved_path": resolved, @"installer": installer.lastPathComponent ?: installer};
    }
    NSString *installError = nil;
    NSDictionary<NSString *, id> *payload = nil;
    if (self.applicationInstaller) {
        payload = self.applicationInstaller(resolved, &installError);
    } else {
        payload = ODInstallIPAWithWorkspace(resolved, &installError);
    }
    if (!payload) {
        if (error) *error = installError.length ? installError : @"App package installation failed";
        return nil;
    }
    NSMutableDictionary<NSString *, id> *result = [payload mutableCopy];
    result[@"package_kind"] = @"app package";
    result[@"path"] = originalPath;
    result[@"resolved_path"] = resolved;
    if (!result[@"installer"]) result[@"installer"] = @"LSApplicationWorkspace";
    return result;
}

#pragma mark - Uninstall

- (NSNumber * _Nullable)installedStatusForPackage:(NSString *)packageID dpkg:(NSString *)dpkg error:(NSString * _Nullable * _Nullable)error {
    NSString *runError = nil;
    NSDictionary<NSString *, id> *run = [self runExecutable:dpkg arguments:@[@"-s", packageID] timeout:30.0 maxBytes:128u * 1024u error:&runError];
    if (!run) {
        if (error) *error = [NSString stringWithFormat:@"dpkg status check failed: %@", runError ?: @"launch failed"];
        return nil;
    }
    if ([run[@"timed_out"] boolValue]) {
        if (error) *error = @"dpkg status check timed out";
        return nil;
    }
    int exitCode = [run[@"exit_code"] isKindOfClass:[NSNumber class]] ? [run[@"exit_code"] intValue] : -1;
    NSString *output = [run[@"output"] isKindOfClass:[NSString class]] ? run[@"output"] : @"";
    BOOL installed = exitCode == 0 && [output containsString:@"Status: install ok installed"];
    return @(installed);
}

- (NSDictionary<NSString *, id> * _Nullable)uninstallPackageIdentifier:(NSString *)packageID error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (!ODInstallPackageIDIsSafe(packageID)) {
        if (error) *error = [NSString stringWithFormat:@"Invalid DEB package identifier: %@", packageID ?: @""];
        return nil;
    }
    NSString *dpkg = [self resolvedDpkgPath];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:dpkg]) {
        if (error) *error = [NSString stringWithFormat:@"dpkg is not installed or not executable: %@", dpkg];
        return nil;
    }
    NSString *checkError = nil;
    NSNumber *before = [self installedStatusForPackage:packageID dpkg:dpkg error:&checkError];
    if (!before) {
        if (error) *error = checkError;
        return nil;
    }
    if (!before.boolValue) {
        if (error) *error = [NSString stringWithFormat:@"DEB package not installed: %@", packageID];
        return nil;
    }
    NSString *runError = nil;
    NSDictionary<NSString *, id> *run = [self runExecutable:dpkg arguments:@[@"-r", packageID] timeout:kODInstallProcessTimeout maxBytes:kODInstallMaxOutputBytes error:&runError];
    if (!run) {
        if (error) *error = [NSString stringWithFormat:@"dpkg remove failed: %@", runError ?: @"launch failed"];
        return nil;
    }
    if ([run[@"timed_out"] boolValue]) {
        if (error) *error = [NSString stringWithFormat:@"dpkg remove timed out after %.0f seconds", kODInstallProcessTimeout];
        return nil;
    }
    int exitCode = [run[@"exit_code"] isKindOfClass:[NSNumber class]] ? [run[@"exit_code"] intValue] : -1;
    if (exitCode != 0) {
        if (error) *error = [NSString stringWithFormat:@"dpkg remove failed: %@",
                             ODInstallTrimmedDetail(run[@"output"], [NSString stringWithFormat:@"exit status %d", exitCode])];
        return nil;
    }
    NSString *verifyError = nil;
    NSNumber *after = [self installedStatusForPackage:packageID dpkg:dpkg error:&verifyError];
    if (!after) {
        if (error) *error = [NSString stringWithFormat:@"dpkg remove verification failed: %@", verifyError ?: @"unknown error"];
        return nil;
    }
    if (after.boolValue) {
        if (error) *error = [NSString stringWithFormat:@"dpkg remove completed but package is still installed: %@", packageID];
        return nil;
    }
    if (![self scheduleSpringBoardRestartAfter:@"DEB package removed" error:error]) return nil;
    return @{@"package_kind": @"DEB package", @"identifier": packageID, @"removed_via": @"dpkg"};
}

- (NSDictionary<NSString *, id> * _Nullable)uninstallBundleIdentifier:(NSString *)bundleId error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (![bundleId isKindOfClass:[NSString class]] || bundleId.length == 0) {
        if (error) *error = @"Empty app or package identifier";
        return nil;
    }
    BOOL (^checker)(NSString *) = self.installedApplicationChecker;
    BOOL installed = checker ? checker(bundleId) : ODInstallCheckApplicationInstalled(bundleId);
    if (!installed) {
        // 与旧工具一致：不是已安装应用时，把该标识当作 DEB 包名尝试 dpkg -r。
        return [self uninstallPackageIdentifier:bundleId error:error];
    }
    NSString *uninstallError = nil;
    BOOL accepted = NO;
    if (self.applicationUninstaller) accepted = self.applicationUninstaller(bundleId, &uninstallError);
    else accepted = ODInstallUninstallApplicationWithWorkspace(bundleId, &uninstallError);
    if (!accepted) {
        if (error) *error = uninstallError.length ? uninstallError : @"uninstallApplication returned NO";
        return nil;
    }
    NSTimeInterval timeout = self.uninstallPollTimeout > 0 ? self.uninstallPollTimeout : 10.0;
    NSTimeInterval interval = self.uninstallPollInterval > 0 ? self.uninstallPollInterval : 0.25;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    BOOL stillInstalled = checker ? checker(bundleId) : ODInstallCheckApplicationInstalled(bundleId);
    while (stillInstalled && [deadline timeIntervalSinceNow] > 0) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0) break;
        [NSThread sleepForTimeInterval:MIN(interval, remaining)];
        stillInstalled = checker ? checker(bundleId) : ODInstallCheckApplicationInstalled(bundleId);
    }
    if (stillInstalled) {
        if (error) *error = [NSString stringWithFormat:@"Uninstall request was accepted, but %@ is still installed", bundleId];
        return nil;
    }
    return @{@"package_kind": @"app/package", @"identifier": bundleId, @"removed_via": @"LSApplicationWorkspace"};
}

@end
