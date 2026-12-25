// Host-only tests for ODDaemonInstallService with injected process runner / installers.
#import <Foundation/Foundation.h>
#import "ODDaemonInstallService.h"
#import <math.h>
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

static NSDictionary *runResult(NSString *output, int exitCode, BOOL timedOut) {
    return @{@"output": output ?: @"", @"stderr": @"", @"exit_code": @(exitCode), @"signal": @(0),
             @"timed_out": @(timedOut), @"cancelled": @NO, @"truncated": @NO, @"duration_ms": @1.0};
}

static NSString *writeExecutable(NSString *dir, NSString *name) {
    NSString *path = [dir stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    [@"#!/bin/sh\nexit 0\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    chmod(path.fileSystemRepresentation, 0755);
    return path;
}

int main(void) { @autoreleasepool {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"od-install-tests-%@", NSUUID.UUID.UUIDString]];
    expect([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL], @"mkdir root");
    NSString *binDir = [root stringByAppendingPathComponent:@"bin"];
    NSString *fakeDpkg = writeExecutable(binDir, @"dpkg");
    NSString *fakeKillall = writeExecutable(binDir, @"killall");
    NSString *fakeAppinst = writeExecutable(binDir, @"appinst");
    NSString *stageDir = [root stringByAppendingPathComponent:@"stage"];
    expect([fm createDirectoryAtPath:stageDir withIntermediateDirectories:NO attributes:nil error:NULL], @"mkdir stage");
    NSString *debPath = [root stringByAppendingPathComponent:@"pkg.deb"];
    NSString *ipaPath = [root stringByAppendingPathComponent:@"app.ipa"];
    NSString *tipaPath = [root stringByAppendingPathComponent:@"app.tipa"];
    NSString *dmgPath = [root stringByAppendingPathComponent:@"pkg.dmg"];
    NSString *dirDebPath = [root stringByAppendingPathComponent:@"folder.deb"];
    expect([@"debdata" writeToFile:debPath atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write deb fixture");
    expect([@"ipadata" writeToFile:ipaPath atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write ipa fixture");
    expect([@"tipadata" writeToFile:tipaPath atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write tipa fixture");
    expect([@"dmgdata" writeToFile:dmgPath atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write dmg fixture");
    expect([fm createDirectoryAtPath:dirDebPath withIntermediateDirectories:NO attributes:nil error:NULL], @"mkdir folder.deb");

    // ================= package id validation =================
    expect(ODInstallPackageIDIsSafe(@"com.example.app"), @"normal id safe");
    expect(ODInstallPackageIDIsSafe(@"a"), @"single char safe");
    expect(ODInstallPackageIDIsSafe(@"A1+b-c.d"), @"plus minus dot allowed after first");
    NSMutableString *id128 = [NSMutableString string];
    for (int i = 0; i < 128; i++) [id128 appendString:@"a"];
    expect(ODInstallPackageIDIsSafe(id128), @"128-char id safe");
    expect(!ODInstallPackageIDIsSafe([id128 stringByAppendingString:@"a"]), @"129-char id rejected");
    expect(!ODInstallPackageIDIsSafe(nil), @"nil id rejected");
    expect(!ODInstallPackageIDIsSafe(@""), @"empty id rejected");
    expect(!ODInstallPackageIDIsSafe(@"-a"), @"leading hyphen rejected");
    expect(!ODInstallPackageIDIsSafe(@".a"), @"leading dot rejected");
    expect(!ODInstallPackageIDIsSafe(@"+a"), @"leading plus rejected");
    expect(!ODInstallPackageIDIsSafe(@"a/b"), @"slash rejected");
    expect(!ODInstallPackageIDIsSafe(@"a b"), @"space rejected");
    expect(!ODInstallPackageIDIsSafe(@"a;rm -rf /"), @"shell metacharacters rejected");
    expect(!ODInstallPackageIDIsSafe(@"a\nb"), @"newline rejected");
    expect(!ODInstallPackageIDIsSafe(@"a_b"), @"underscore rejected");
    expect(!ODInstallPackageIDIsSafe(@"é"), @"non-ASCII rejected");

    // ================= defaults =================
    expect([ODDaemonInstallService sharedService] == [ODDaemonInstallService sharedService], @"sharedService singleton");
    ODDaemonInstallService *shared = [ODDaemonInstallService sharedService];
    expect(shared.schedulesSpringBoardRestart && fabs(shared.restartDelay - 0.8) < 0.001 && fabs(shared.uninstallPollTimeout - 10.0) < 0.001 && fabs(shared.uninstallPollInterval - 0.25) < 0.001, @"defaults on shared service");

    ODDaemonInstallService *svc = [[ODDaemonInstallService alloc] init];
    expect(svc.schedulesSpringBoardRestart && fabs(svc.restartDelay - 0.8) < 0.001 && fabs(svc.uninstallPollTimeout - 10.0) < 0.001 && fabs(svc.uninstallPollInterval - 0.25) < 0.001, @"defaults on fresh instance");
    svc.dpkgPath = fakeDpkg;
    svc.killallPath = fakeKillall;
    svc.stagingDirectory = stageDir;

    // ---- scripted state shared by the injected runner ----
    __block int calls = 0;
    __block NSMutableArray<NSArray<NSString *> *> *invocations = [NSMutableArray array];
    __block NSString *lastExe = nil;
    __block NSTimeInterval lastTimeout = 0;
    __block NSUInteger lastMaxBytes = 0;
    __block NSString *stagedSeen = nil;
    __block BOOL stagedExistsDuringRun = NO;
    __block BOOL stagedContentMatches = NO;
    __block int installExit = 0; __block NSString *installOutput = @""; __block BOOL installTimedOut = NO; __block BOOL installNil = NO; __block NSString *installLaunchError = nil;
    __block int statusExit = 0; __block NSString *statusOutput = @"Package: com.example.app\nStatus: install ok installed\n"; __block BOOL statusTimedOut = NO; __block BOOL statusNil = NO; __block NSString *statusLaunchError = nil;
    __block int verifyExit = 1; __block NSString *verifyOutput = @"dpkg-query: package is not installed"; __block BOOL verifyTimedOut = NO; __block BOOL verifyNil = NO; __block NSString *verifyLaunchError = nil;
    __block int removeExit = 0; __block NSString *removeOutput = @""; __block BOOL removeTimedOut = NO; __block BOOL removeNil = NO; __block NSString *removeLaunchError = nil;
    __block int statusCalls = 0;
    __block int restartCalls = 0; __block NSTimeInterval restartDelaySeen = 0; __block NSString *restartKillallSeen = nil;

    void (^reset)(void) = ^{
        calls = 0; invocations = [NSMutableArray array]; lastExe = nil; lastTimeout = 0; lastMaxBytes = 0;
        stagedSeen = nil; stagedExistsDuringRun = NO; stagedContentMatches = NO;
        installExit = 0; installOutput = @""; installTimedOut = NO; installNil = NO; installLaunchError = nil;
        statusExit = 0; statusOutput = @"Package: com.example.app\nStatus: install ok installed\n"; statusTimedOut = NO; statusNil = NO; statusLaunchError = nil;
        verifyExit = 1; verifyOutput = @"dpkg-query: package is not installed"; verifyTimedOut = NO; verifyNil = NO; verifyLaunchError = nil;
        removeExit = 0; removeOutput = @""; removeTimedOut = NO; removeNil = NO; removeLaunchError = nil;
        statusCalls = 0; restartCalls = 0; restartDelaySeen = 0; restartKillallSeen = nil;
    };

    svc.processRunner = ^NSDictionary *(NSString *exe, NSArray<NSString *> *args, NSTimeInterval timeout, NSUInteger maxBytes, NSString *__autoreleasing *e) {
        calls++;
        [invocations addObject:args];
        lastExe = exe; lastTimeout = timeout; lastMaxBytes = maxBytes;
        NSString *op = args.firstObject;
        if ([op isEqual:@"-i"]) {
            stagedSeen = args.count > 1 ? args[1] : nil;
            stagedExistsDuringRun = stagedSeen.length && [[NSFileManager defaultManager] fileExistsAtPath:stagedSeen];
            stagedContentMatches = stagedExistsDuringRun && [[NSString stringWithContentsOfFile:stagedSeen encoding:NSUTF8StringEncoding error:NULL] isEqual:@"debdata"];
            if (installNil) { if (e) *e = installLaunchError; return nil; }
            return runResult(installOutput, installExit, installTimedOut);
        }
        if ([op isEqual:@"-s"]) {
            statusCalls++;
            if (statusCalls == 1) {
                if (statusNil) { if (e) *e = statusLaunchError; return nil; }
                return runResult(statusOutput, statusExit, statusTimedOut);
            }
            if (verifyNil) { if (e) *e = verifyLaunchError; return nil; }
            return runResult(verifyOutput, verifyExit, verifyTimedOut);
        }
        if ([op isEqual:@"-r"]) {
            if (removeNil) { if (e) *e = removeLaunchError; return nil; }
            return runResult(removeOutput, removeExit, removeTimedOut);
        }
        // Any other invocation is the IPA installer receiving the package path.
        if (installNil) { if (e) *e = installLaunchError; return nil; }
        return runResult(installOutput, installExit, installTimedOut);
    };
    svc.restartScheduler = ^(NSTimeInterval delay, NSString *killall) {
        restartCalls++; restartDelaySeen = delay; restartKillallSeen = killall;
    };
    reset();

    NSString *err = nil;
    NSDictionary *r = nil;

    // ================= install validation =================
    r = [svc installPackageAtPath:@"" error:&err];
    expect(r == nil && [err isEqual:@"path is required"], @"empty install path");
    err = nil;
    r = [svc installPackageAtPath:@"relative/pkg.deb" error:&err];
    expect(r == nil && [err isEqual:@"path must be absolute: relative/pkg.deb"], [@"relative path: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    NSString *missingDeb = [root stringByAppendingPathComponent:@"missing.deb"];
    r = [svc installPackageAtPath:missingDeb error:&err];
    expect(r == nil && [err isEqual:[NSString stringWithFormat:@"File not found: %@", missingDeb]], [@"missing file: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    r = [svc installPackageAtPath:dirDebPath error:&err];
    expect(r == nil && [err isEqual:[NSString stringWithFormat:@"path is a directory: %@", dirDebPath]], [@"directory path: " stringByAppendingString:err ?: @"nil"]);
    err = nil;
    r = [svc installPackageAtPath:dmgPath error:&err];
    expect(r == nil && [err isEqual:@"Unsupported package type: .dmg (expected .deb, .ipa or .tipa)"], [@"unsupported type: " stringByAppendingString:err ?: @"nil"]);
    expect(calls == 0, @"validation failures never invoke a process");

    svc.dpkgPath = [binDir stringByAppendingPathComponent:@"no-dpkg"];
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err isEqual:[NSString stringWithFormat:@"dpkg is not installed or not executable: %@", svc.dpkgPath]], [@"dpkg missing: " stringByAppendingString:err ?: @"nil"]);
    svc.dpkgPath = fakeDpkg;

    // ================= DEB install =================
    reset();
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r != nil && err == nil, [@"deb install: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"package_kind"] isEqual:@"DEB package"] && [r[@"path"] isEqual:debPath] && [r[@"resolved_path"] isEqual:debPath] && [r[@"installer"] isEqual:fakeDpkg], [NSString stringWithFormat:@"deb payload: %@", r]);
    expect(calls == 1 && [invocations[0][0] isEqual:@"-i"] && [invocations[0][1] hasPrefix:[stageDir stringByAppendingString:@"/odebug-dpkg-"]] && [invocations[0][1] hasSuffix:@".deb"], [NSString stringWithFormat:@"dpkg -i staged args: %@", invocations]);
    expect(lastExe == fakeDpkg || [lastExe isEqual:fakeDpkg], @"runner got dpkg path");
    expect(fabs(lastTimeout - 180.0) < 0.001 && lastMaxBytes == 512u * 1024u, @"dpkg install timeout 180 / 512 KiB");
    expect(stagedExistsDuringRun && stagedContentMatches, @"staged copy exists during dpkg run with original content");
    expect(![fm fileExistsAtPath:stagedSeen], @"staged copy removed after dpkg run");
    expect(restartCalls == 1 && fabs(restartDelaySeen - 0.8) < 0.001 && [restartKillallSeen isEqual:fakeKillall], [NSString stringWithFormat:@"restart scheduled: %d %.2f %@", restartCalls, restartDelaySeen, restartKillallSeen]);

    reset();
    svc.restartDelay = 2.5;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r != nil && restartCalls == 1 && fabs(restartDelaySeen - 2.5) < 0.001, @"custom restart delay honored");
    reset();
    svc.restartDelay = 0;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r != nil && restartCalls == 1 && fabs(restartDelaySeen - 0.8) < 0.001, @"non-positive restart delay falls back to 0.8");
    svc.restartDelay = 0.8;

    reset();
    svc.schedulesSpringBoardRestart = NO;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r != nil && err == nil && restartCalls == 0, @"restart disabled skips scheduler");
    svc.schedulesSpringBoardRestart = YES;

    reset();
    svc.killallPath = [binDir stringByAppendingPathComponent:@"no-killall"];
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err isEqual:@"DEB package installed but SpringBoard restart could not be scheduled: killall not found"], [@"killall missing: " stringByAppendingString:err ?: @"nil"]);
    expect(restartCalls == 0 && calls == 1, @"killall missing reported as scheduling failure");
    svc.killallPath = fakeKillall;

    // uppercase extension accepted
    reset();
    NSString *upperDeb = [root stringByAppendingPathComponent:@"UPPER.DEB"];
    expect([@"debdata" writeToFile:upperDeb atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"write upper deb");
    r = [svc installPackageAtPath:upperDeb error:&err];
    expect(r != nil && [r[@"package_kind"] isEqual:@"DEB package"] && [r[@"path"] isEqual:upperDeb], @"uppercase .DEB extension accepted");

    // ---- DEB install failure modes ----
    reset(); installNil = YES; installLaunchError = @"spawn fail";
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err isEqual:@"dpkg install failed: spawn fail"], [@"dpkg launch failure: " stringByAppendingString:err ?: @"nil"]);
    expect(stagedSeen != nil && ![fm fileExistsAtPath:stagedSeen], @"staged copy cleaned after launch failure");
    expect(restartCalls == 0, @"no restart scheduled on failure");

    reset(); installTimedOut = YES; installExit = -1;
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err isEqual:@"dpkg install timed out after 180 seconds"], [@"dpkg timeout: " stringByAppendingString:err ?: @"nil"]);
    expect(restartCalls == 0, @"no restart on timeout");

    reset(); installExit = 1; installOutput = @"  dpkg: dependency problems\n  leaving unconfigured\n";
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err isEqual:@"dpkg install failed: dpkg: dependency problems\n  leaving unconfigured"], [@"dpkg non-zero trimmed output: " stringByAppendingString:err ?: @"nil"]);

    reset(); installExit = 7; installOutput = @"   \n";
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err isEqual:@"dpkg install failed: exit status 7"], [@"dpkg blank output fallback: " stringByAppendingString:err ?: @"nil"]);

    reset(); installExit = 1;
    NSMutableString *longOut = [NSMutableString string];
    for (int i = 0; i < 5000; i++) [longOut appendString:@"x"];
    [longOut appendString:@"TAIL"];
    installOutput = longOut;
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err hasPrefix:@"dpkg install failed: "] && [err hasSuffix:@"TAIL"] && [err length] == [@"dpkg install failed: " length] + 4000, [NSString stringWithFormat:@"dpkg detail capped at 4000 tail chars, got %lu", (unsigned long)[err length]]);

    reset();
    svc.stagingDirectory = [root stringByAppendingPathComponent:@"absent-stage"];
    err = nil;
    r = [svc installPackageAtPath:debPath error:&err];
    expect(r == nil && [err hasPrefix:@"Cannot stage DEB package:"], [@"staging failure: " stringByAppendingString:err ?: @"nil"]);
    expect(calls == 0, @"dpkg never invoked when staging fails");
    svc.stagingDirectory = stageDir;

    // ================= IPA / TIPA via appinst =================
    svc.ipaInstallerPath = fakeAppinst;
    reset();
    r = [svc installPackageAtPath:ipaPath error:&err];
    expect(r != nil && err == nil && calls == 1, [@"ipa appinst: " stringByAppendingString:err ?: @"nil"]);
    expect([invocations[0] isEqual:(@[ipaPath])] && lastExe == fakeAppinst, @"appinst receives resolved ipa path only");
    expect([r[@"package_kind"] isEqual:@"app package"] && [r[@"installer"] isEqual:@"appinst"] && [r[@"path"] isEqual:ipaPath] && [r[@"resolved_path"] isEqual:ipaPath], [NSString stringWithFormat:@"ipa payload: %@", r]);
    expect(fabs(lastTimeout - 180.0) < 0.001 && lastMaxBytes == 512u * 1024u, @"appinst timeout 180 / 512 KiB");
    expect(restartCalls == 0, @"ipa install does not schedule SpringBoard restart");

    reset();
    r = [svc installPackageAtPath:tipaPath error:&err];
    expect(r != nil && [r[@"package_kind"] isEqual:@"app package"] && [r[@"path"] isEqual:tipaPath] && [r[@"installer"] isEqual:@"appinst"], @"tipa accepted via appinst");

    reset(); installExit = 1; installOutput = @"bad ipa\n";
    err = nil;
    r = [svc installPackageAtPath:ipaPath error:&err];
    expect(r == nil && [err isEqual:@"App package installation failed: bad ipa"], [@"appinst failure: " stringByAppendingString:err ?: @"nil"]);
    reset(); installTimedOut = YES; installExit = -1;
    err = nil;
    r = [svc installPackageAtPath:ipaPath error:&err];
    expect(r == nil && [err isEqual:@"App package installation timed out after 180 seconds"], [@"appinst timeout: " stringByAppendingString:err ?: @"nil"]);
    reset(); installNil = YES; installLaunchError = nil;
    err = nil;
    r = [svc installPackageAtPath:ipaPath error:&err];
    expect(r == nil && [err isEqual:@"App package installation failed: launch failed"], [@"appinst launch failure: " stringByAppendingString:err ?: @"nil"]);

    // ================= IPA via injected applicationInstaller =================
    svc.ipaInstallerPath = [binDir stringByAppendingPathComponent:@"absent-appinst"];
    __block NSString *installerSawPath = nil;
    __block int installerCalls = 0;
    __block NSDictionary *installerReply = nil;
    __block NSString *installerError = nil;
    svc.applicationInstaller = ^NSDictionary *(NSString *resolvedPath, NSString *__autoreleasing *e) {
        installerCalls++; installerSawPath = resolvedPath;
        if (!installerReply) { if (e) *e = installerError; return nil; }
        return installerReply;
    };
    reset();
    installerCalls = 0; installerError = nil; installerReply = @{@"package_kind": @"app package", @"installer": @"Injected", @"extra": @1};
    r = [svc installPackageAtPath:ipaPath error:&err];
    expect(r != nil && err == nil && installerCalls == 1 && [installerSawPath isEqual:ipaPath], @"injected installer called with resolved path");
    expect([r[@"installer"] isEqual:@"Injected"] && [r[@"extra"] isEqual:@1] && [r[@"path"] isEqual:ipaPath] && [r[@"resolved_path"] isEqual:ipaPath] && [r[@"package_kind"] isEqual:@"app package"], [NSString stringWithFormat:@"injected payload merged: %@", r]);
    expect(calls == 0 && restartCalls == 0, @"no process runner or restart for injected installer");

    reset();
    installerReply = @{@"package_kind": @"app package"};
    r = [svc installPackageAtPath:tipaPath error:&err];
    expect(r != nil && [r[@"installer"] isEqual:@"LSApplicationWorkspace"] && [r[@"path"] isEqual:tipaPath], [NSString stringWithFormat:@"default installer label filled: %@", r]);

    installerReply = nil; installerError = @"injected install failed";
    err = nil;
    r = [svc installPackageAtPath:ipaPath error:&err];
    expect(r == nil && [err isEqual:@"injected install failed"], [@"injected installer error forwarded: " stringByAppendingString:err ?: @"nil"]);
    installerError = nil;
    err = nil;
    r = [svc installPackageAtPath:ipaPath error:&err];
    expect(r == nil && [err isEqual:@"App package installation failed"], [@"injected installer nil without error: " stringByAppendingString:err ?: @"nil"]);
    installerReply = nil;
    svc.ipaInstallerPath = nil;
    svc.applicationInstaller = nil;

    // ================= DEB uninstall =================
    err = nil;
    r = [svc uninstallPackageIdentifier:@"bad id" error:&err];
    expect(r == nil && [err isEqual:@"Invalid DEB package identifier: bad id"], [@"unsafe package id: " stringByAppendingString:err ?: @"nil"]);
    expect(calls == 0, @"unsafe id never reaches dpkg");

    reset();
    NSString *savedDpkg = svc.dpkgPath;
    svc.dpkgPath = [binDir stringByAppendingPathComponent:@"no-dpkg"];
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:[NSString stringWithFormat:@"dpkg is not installed or not executable: %@", svc.dpkgPath]], [@"uninstall dpkg missing: " stringByAppendingString:err ?: @"nil"]);
    svc.dpkgPath = savedDpkg;

    reset(); statusExit = 1; statusOutput = @"dpkg-query: package 'com.example.app' is not installed\n";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"DEB package not installed: com.example.app"], [@"not installed: " stringByAppendingString:err ?: @"nil"]);
    expect(calls == 1 && [invocations[0] isEqual:(@[@"-s", @"com.example.app"])], @"only status check when not installed");

    reset(); statusExit = 0; statusOutput = @"Package: com.example.app\nStatus: deinstall ok config-files\n";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"DEB package not installed: com.example.app"], @"status line must say install ok installed");

    reset(); statusExit = 1; statusOutput = @"Status: install ok installed\n";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"DEB package not installed: com.example.app"], @"non-zero status exit means not installed");

    reset(); statusNil = YES; statusLaunchError = @"spawn err";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"dpkg status check failed: spawn err"], [@"status launch failure: " stringByAppendingString:err ?: @"nil"]);

    reset(); statusTimedOut = YES; statusExit = -1;
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"dpkg status check timed out"], [@"status timeout: " stringByAppendingString:err ?: @"nil"]);

    // ---- success flow ----
    reset();
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r != nil && err == nil, [@"deb uninstall: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"package_kind"] isEqual:@"DEB package"] && [r[@"identifier"] isEqual:@"com.example.app"] && [r[@"removed_via"] isEqual:@"dpkg"], [NSString stringWithFormat:@"uninstall payload: %@", r]);
    expect(calls == 3 && [invocations[0] isEqual:(@[@"-s", @"com.example.app"])] && [invocations[1] isEqual:(@[@"-r", @"com.example.app"])] && [invocations[2] isEqual:(@[@"-s", @"com.example.app"])], [NSString stringWithFormat:@"dpkg sequence -s -r -s: %@", invocations]);
    expect(restartCalls == 1 && fabs(restartDelaySeen - 0.8) < 0.001 && [restartKillallSeen isEqual:fakeKillall], @"uninstall schedules SpringBoard restart");

    reset(); svc.schedulesSpringBoardRestart = NO;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r != nil && restartCalls == 0, @"uninstall restart disabled");
    svc.schedulesSpringBoardRestart = YES;

    reset(); removeExit = 1; removeOutput = @"rm failed";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"dpkg remove failed: rm failed"], [@"remove failure: " stringByAppendingString:err ?: @"nil"]);
    expect(calls == 2 && restartCalls == 0, @"no verification/restart after failed remove");

    reset(); removeTimedOut = YES; removeExit = -1;
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"dpkg remove timed out after 180 seconds"], [@"remove timeout: " stringByAppendingString:err ?: @"nil"]);

    reset(); removeNil = YES; removeLaunchError = @"spawn remove";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"dpkg remove failed: spawn remove"], [@"remove launch failure: " stringByAppendingString:err ?: @"nil"]);

    reset(); verifyExit = 0; verifyOutput = @"Status: install ok installed\n";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"dpkg remove completed but package is still installed: com.example.app"], [@"still installed after remove: " stringByAppendingString:err ?: @"nil"]);
    expect(restartCalls == 0, @"no restart when still installed");

    reset(); verifyNil = YES; verifyLaunchError = @"verify boom";
    err = nil;
    r = [svc uninstallPackageIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"dpkg remove verification failed: dpkg status check failed: verify boom"], [@"verify launch failure: " stringByAppendingString:err ?: @"nil"]);

    // ================= uninstallBundleIdentifier =================
    __block int checkerCalls = 0;
    __block int uninstallerCalls = 0;
    __block BOOL uninstallerAccepts = YES;
    __block NSString *uninstallerError = nil;
    __block int pollsUntilGone = 0;
    __block NSString *uninstallerSawID = nil;
    svc.installedApplicationChecker = ^BOOL(NSString *bundleId) {
        (void)bundleId; checkerCalls++;
        if (pollsUntilGone > 0) { pollsUntilGone--; return YES; }
        return NO;
    };
    svc.applicationUninstaller = ^BOOL(NSString *bundleId, NSString *__autoreleasing *e) {
        uninstallerCalls++; uninstallerSawID = bundleId;
        if (!uninstallerAccepts) { if (e) *e = uninstallerError; return NO; }
        return YES;
    };

    err = nil;
    r = [svc uninstallBundleIdentifier:@"" error:&err];
    expect(r == nil && [err isEqual:@"Empty app or package identifier"], @"empty bundle id");

    // not installed as app → dpkg fallback
    reset(); checkerCalls = 0; uninstallerCalls = 0; pollsUntilGone = 0;
    r = [svc uninstallBundleIdentifier:@"com.example.app" error:&err];
    expect(r != nil && err == nil, [@"fallback deb uninstall: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"removed_via"] isEqual:@"dpkg"] && [r[@"identifier"] isEqual:@"com.example.app"] && [r[@"package_kind"] isEqual:@"DEB package"], [NSString stringWithFormat:@"fallback payload: %@", r]);
    expect(checkerCalls == 1 && uninstallerCalls == 0 && calls == 3 && restartCalls == 1, @"checker then dpkg path, uninstaller unused");
    expect(restartCalls == 1 && [restartKillallSeen isEqual:fakeKillall], @"fallback deb uninstall schedules restart");

    reset(); checkerCalls = 0; pollsUntilGone = 0;
    err = nil;
    r = [svc uninstallBundleIdentifier:@"bad id" error:&err];
    expect(r == nil && [err isEqual:@"Invalid DEB package identifier: bad id"] && calls == 0, [@"unsafe id in fallback: " stringByAppendingString:err ?: @"nil"]);

    // installed app → immediate removal confirmed
    reset(); checkerCalls = 0; uninstallerCalls = 0; pollsUntilGone = 1;
    r = [svc uninstallBundleIdentifier:@"com.example.app" error:&err];
    expect(r != nil && err == nil, [@"app uninstall: " stringByAppendingString:err ?: @"nil"]);
    expect([r[@"package_kind"] isEqual:@"app/package"] && [r[@"identifier"] isEqual:@"com.example.app"] && [r[@"removed_via"] isEqual:@"LSApplicationWorkspace"], [NSString stringWithFormat:@"app uninstall payload: %@", r]);
    expect(checkerCalls == 2 && uninstallerCalls == 1 && [uninstallerSawID isEqual:@"com.example.app"] && calls == 0, @"checker, uninstaller, checker; no dpkg");
    expect(restartCalls == 0, @"app uninstall does not schedule SpringBoard restart");

    // installed app → still installed for a few polls, then gone
    reset(); checkerCalls = 0; uninstallerCalls = 0; pollsUntilGone = 4;
    svc.uninstallPollInterval = 0.01; svc.uninstallPollTimeout = 2.0;
    r = [svc uninstallBundleIdentifier:@"com.example.app" error:&err];
    expect(r != nil && err == nil && checkerCalls == 5, [NSString stringWithFormat:@"polling until gone: calls=%d err=%@", checkerCalls, err]);

    // uninstaller rejects with error
    reset(); checkerCalls = 0; uninstallerCalls = 0; pollsUntilGone = 1; uninstallerAccepts = NO; uninstallerError = @"denied by workspace";
    err = nil;
    r = [svc uninstallBundleIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"denied by workspace"] && checkerCalls == 1 && uninstallerCalls == 1, [@"uninstaller rejection: " stringByAppendingString:err ?: @"nil"]);

    reset(); checkerCalls = 0; uninstallerCalls = 0; pollsUntilGone = 1; uninstallerAccepts = NO; uninstallerError = nil;
    err = nil;
    r = [svc uninstallBundleIdentifier:@"com.example.app" error:&err];
    expect(r == nil && [err isEqual:@"uninstallApplication returned NO"], [@"uninstaller NO default message: " stringByAppendingString:err ?: @"nil"]);

    // accepted but never disappears → timeout error
    reset(); checkerCalls = 0; uninstallerCalls = 0; pollsUntilGone = 1000000; uninstallerAccepts = YES; uninstallerError = nil;
    svc.uninstallPollInterval = 0.02; svc.uninstallPollTimeout = 0.12;
    NSDate *started = [NSDate date];
    err = nil;
    r = [svc uninstallBundleIdentifier:@"com.example.app" error:&err];
    NSTimeInterval elapsed = -[started timeIntervalSinceNow];
    expect(r == nil && [err isEqual:@"Uninstall request was accepted, but com.example.app is still installed"], [@"still installed after polling: " stringByAppendingString:err ?: @"nil"]);
    expect(elapsed >= 0.10 && elapsed < 1.5, [NSString stringWithFormat:@"polling bounded by timeout, elapsed %.3f", elapsed]);
    expect(checkerCalls >= 2 && uninstallerCalls == 1, @"polled more than once");
    expect(restartCalls == 0, @"no restart on failed app uninstall");

    svc.installedApplicationChecker = nil;
    svc.applicationUninstaller = nil;
    svc.processRunner = nil;
    svc.restartScheduler = nil;
    [fm removeItemAtPath:root error:NULL];
    printf("test_daemon_install_service: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
