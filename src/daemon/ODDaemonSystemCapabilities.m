// 批次5：系统管理九件套（run_command / install_app / uninstall_app / list_dir / read_file /
// write_file / get_syslog / get_crash_logs / read_crash_log）。
// 只负责参数整形与 ODResult 包装；进程、文件、日志、安装逻辑分别在
// ODDaemonProcessRunner / ODDaemonFileService / ODDaemonLogService / ODDaemonInstallService。
#import "ODRouter.h"
#import "ODDaemonProcessRunner.h"
#import "ODDaemonFileService.h"
#import "ODDaemonLogService.h"
#import "ODDaemonInstallService.h"
#import <math.h>

static NSInteger ODSystemIntegerParam(NSDictionary<NSString *, id> *params, NSString *key, NSInteger fallback) {
    id value = params[key];
    if (![value isKindOfClass:[NSNumber class]]) return fallback;
    double d = [value doubleValue];
    if (!isfinite(d)) return fallback;
    if (d > (double)NSIntegerMax) return NSIntegerMax;
    if (d < (double)NSIntegerMin) return NSIntegerMin;
    return (NSInteger)d;
}

static BOOL ODSystemBoolParam(NSDictionary<NSString *, id> *params, NSString *key, BOOL fallback) {
    id value = params[key];
    if (![value isKindOfClass:[NSNumber class]]) return fallback;
    return [value boolValue];
}

static NSString *ODSystemStringParam(NSDictionary<NSString *, id> *params, NSString *key) {
    id value = params[key];
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

#pragma mark - run_command

static ODResult *ODCap_run_command(NSDictionary<NSString *, id> *p, ODRequest *req) {
    NSString *command = ODSystemStringParam(p, @"command");
    if (command.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"command is required"];
    double timeout = 10.0;
    id timeoutValue = p[@"timeout"];
    if ([timeoutValue isKindOfClass:[NSNumber class]]) {
        timeout = [timeoutValue doubleValue];
        if (!isfinite(timeout) || timeout <= 0) timeout = 10.0;
        if (timeout > 30.0) timeout = 30.0;
    }
    NSString *shell = ODResolvedJailbreakPath(@"/bin/sh");
    NSString *launchError = nil;
    NSDictionary<NSString *, id> *run = ODRunProcess(shell, @[@"-lc", command], ODJailbreakEnvironment(), YES, timeout,
                                                    512u * 1024u, ^BOOL { return req.isCancelled; }, &launchError);
    if (!run) {
        return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:@"Failed to run command: %@", launchError ?: @"launch failed"]];
    }
    NSString *output = [run[@"output"] isKindOfClass:[NSString class]] ? run[@"output"] : @"";
    if ([run[@"cancelled"] boolValue]) {
        NSDictionary *payload = @{@"exit_code": @(-1), @"output": output};
        return [ODResult error:ODCodeCancelled message:@"Command cancelled" payload:payload];
    }
    if ([run[@"timed_out"] boolValue]) {
        NSDictionary *payload = @{@"exit_code": @(-1), @"output": output};
        NSString *message = [NSString stringWithFormat:@"Command timed out after %.1f seconds", timeout];
        return [ODResult error:ODCodeTimeout message:message payload:payload];
    }
    if ([run[@"truncated"] boolValue]) output = [output stringByAppendingString:@"\n... (output truncated)"];
    int exitCode = [run[@"exit_code"] isKindOfClass:[NSNumber class]] ? [run[@"exit_code"] intValue] : -1;
    NSDictionary *payload = @{@"exit_code": @(exitCode), @"output": output ?: @""};
    if (exitCode != 0) {
        return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:@"Command exited with status %d", exitCode] payload:payload];
    }
    return [ODResult okWithPayload:payload message:@"命令执行完成"];
}

#pragma mark - install_app / uninstall_app

static ODResult *ODCap_install_app(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *path = ODSystemStringParam(p, @"path");
    if (path.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"Missing required parameter: path"];
    NSString *error = nil;
    NSDictionary<NSString *, id> *payload = [[ODDaemonInstallService sharedService] installPackageAtPath:path error:&error];
    if (!payload) {
        return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:@"Install failed: %@", error ?: @"unknown error"]];
    }
    NSString *kind = [payload[@"package_kind"] isKindOfClass:[NSString class]] ? payload[@"package_kind"] : @"app package";
    NSString *message = [NSString stringWithFormat:@"Installed %@ from %@", kind, path];
    return [ODResult okWithPayload:payload message:message];
}

static ODResult *ODCap_uninstall_app(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    id bundleValue = p[@"bundle_id"];
    id packageValue = p[@"package_id"];
    if (bundleValue != nil && packageValue != nil) {
        return [ODResult error:ODCodeInvalidArgument message:@"Provide either bundle_id or package_id, not both"];
    }
    if (bundleValue == nil && packageValue == nil) {
        return [ODResult error:ODCodeInvalidArgument message:@"Missing required parameter: bundle_id or package_id"];
    }
    NSString *identifier = nil;
    BOOL packageID = NO;
    if (packageValue != nil) {
        if (![packageValue isKindOfClass:[NSString class]] || [(NSString *)packageValue length] == 0) {
            return [ODResult error:ODCodeInvalidArgument message:@"package_id must be a non-empty string"];
        }
        identifier = packageValue;
        packageID = YES;
    } else {
        if (![bundleValue isKindOfClass:[NSString class]] || [(NSString *)bundleValue length] == 0) {
            return [ODResult error:ODCodeInvalidArgument message:@"bundle_id must be a non-empty string"];
        }
        identifier = bundleValue;
    }
    NSString *error = nil;
    ODDaemonInstallService *service = [ODDaemonInstallService sharedService];
    NSDictionary<NSString *, id> *payload = packageID
        ? [service uninstallPackageIdentifier:identifier error:&error]
        : [service uninstallBundleIdentifier:identifier error:&error];
    if (!payload) {
        return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:@"Uninstall failed: %@", error ?: @"unknown error"]];
    }
    NSString *kind = packageID ? @"DEB package" : ([payload[@"package_kind"] isKindOfClass:[NSString class]] ? payload[@"package_kind"] : @"app/package");
    return [ODResult okWithPayload:payload message:[NSString stringWithFormat:@"Uninstalled %@ %@", kind, identifier]];
}

#pragma mark - list_dir / read_file / write_file

static ODResult *ODCap_list_dir(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *path = ODSystemStringParam(p, @"path");
    if (path.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"path is required"];
    NSString *error = nil;
    NSDictionary<NSString *, id> *payload = [[ODDaemonFileService sharedService] listDirectoryAtPath:path error:&error];
    if (!payload) return [ODResult error:ODCodeFailed message:error ?: @"list failed"];
    NSUInteger count = [payload[@"entries"] isKindOfClass:[NSArray class]] ? [payload[@"entries"] count] : 0;
    return [ODResult okWithPayload:payload message:[NSString stringWithFormat:@"已列出 %lu 项", (unsigned long)count]];
}

static ODResult *ODCap_read_file(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *path = ODSystemStringParam(p, @"path");
    if (path.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"path is required"];
    NSInteger maxBytes = ODSystemIntegerParam(p, @"max_bytes", 0);
    if (maxBytes < 0) maxBytes = 0;
    BOOL binary = ODSystemBoolParam(p, @"binary", NO);
    NSString *error = nil;
    NSDictionary<NSString *, id> *payload = [[ODDaemonFileService sharedService] readFileAtPath:path maxBytes:(NSUInteger)maxBytes binary:binary error:&error];
    if (!payload) return [ODResult error:ODCodeFailed message:error ?: @"read failed"];
    return [ODResult okWithPayload:payload message:@"文件读取完成"];
}

static ODResult *ODCap_write_file(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *path = ODSystemStringParam(p, @"path");
    if (path.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"path is required"];
    NSString *content = ODSystemStringParam(p, @"content");
    if (content == nil) return [ODResult error:ODCodeInvalidArgument message:@"content is required"];
    NSString *encoding = ODSystemStringParam(p, @"encoding");
    NSString *error = nil;
    NSDictionary<NSString *, id> *payload = [[ODDaemonFileService sharedService] writeFileAtPath:path content:content encoding:encoding error:&error];
    if (!payload) return [ODResult error:ODCodeFailed message:error ?: @"write failed"];
    NSUInteger bytes = [payload[@"bytes_written"] isKindOfClass:[NSNumber class]] ? [payload[@"bytes_written"] unsignedIntegerValue] : 0;
    return [ODResult okWithPayload:payload message:[NSString stringWithFormat:@"已写入 %lu 字节", (unsigned long)bytes]];
}

#pragma mark - get_syslog / get_crash_logs / read_crash_log

static ODResult *ODCap_get_syslog(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *process = ODSystemStringParam(p, @"process");
    NSString *level = ODSystemStringParam(p, @"level");
    NSInteger lastSeconds = ODSystemIntegerParam(p, @"last_seconds", 60);
    NSInteger maxLines = ODSystemIntegerParam(p, @"max_lines", 0);
    NSString *error = nil;
    NSDictionary<NSString *, id> *payload = [[ODDaemonLogService sharedService] syslogWithProcess:process level:level lastSeconds:lastSeconds maxLines:maxLines error:&error];
    if (!payload) return [ODResult error:ODCodeFailed message:error ?: @"syslog capture failed"];
    NSUInteger count = [payload[@"count"] isKindOfClass:[NSNumber class]] ? [payload[@"count"] unsignedIntegerValue] : 0;
    return [ODResult okWithPayload:payload message:[NSString stringWithFormat:@"已采集 %lu 条日志", (unsigned long)count]];
}

static ODResult *ODCap_get_crash_logs(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *bundleId = ODSystemStringParam(p, @"bundle_id");
    NSInteger limit = ODSystemIntegerParam(p, @"limit", 0);
    NSString *error = nil;
    NSDictionary<NSString *, id> *payload = [[ODDaemonLogService sharedService] crashLogsForBundleId:bundleId limit:limit error:&error];
    if (!payload) return [ODResult error:ODCodeFailed message:error ?: @"crash log scan failed"];
    NSUInteger count = [payload[@"count"] isKindOfClass:[NSNumber class]] ? [payload[@"count"] unsignedIntegerValue] : 0;
    return [ODResult okWithPayload:payload message:[NSString stringWithFormat:@"找到 %lu 份崩溃报告", (unsigned long)count]];
}

static ODResult *ODCap_read_crash_log(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *path = ODSystemStringParam(p, @"path");
    if (path.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"path is required"];
    NSString *error = nil;
    NSDictionary<NSString *, id> *payload = [[ODDaemonLogService sharedService] crashLogContentAtPath:path error:&error];
    if (!payload) return [ODResult error:ODCodeFailed message:error ?: @"crash log read failed"];
    return [ODResult okWithPayload:payload message:@"崩溃报告读取完成"];
}

#pragma mark - 注册（odebugd）

OD_CAPABILITY(@"run_command", OD_RISK_SYSTEM, @"在设备上通过 shell 执行命令并返回退出码与输出（默认超时 10 秒，最大 30 秒）",
    @"{\"type\":\"object\",\"properties\":{\"command\":{\"type\":\"string\",\"description\":\"要执行的 shell 命令\"},\"timeout\":{\"type\":\"number\",\"description\":\"超时秒数，默认 10，最大 30\"}},\"required\":[\"command\"]}", ODCap_run_command)

OD_CAPABILITY(@"install_app", OD_RISK_SYSTEM, @"安装设备上的 .deb/.ipa/.tipa 包（DEB 用 dpkg -i；IPA 用 appinst/ipainstaller 或系统安装接口；成功后调度 SpringBoard 重启）",
    @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\",\"description\":\"设备上的包文件绝对路径（.deb/.ipa/.tipa）\"}},\"required\":[\"path\"]}", ODCap_install_app)

OD_CAPABILITY(@"uninstall_app", OD_RISK_SYSTEM, @"卸载应用（bundle_id）或 DEB 包（package_id），二者只能给一个",
    @"{\"type\":\"object\",\"properties\":{\"bundle_id\":{\"type\":\"string\",\"description\":\"应用 Bundle ID\"},\"package_id\":{\"type\":\"string\",\"description\":\"DEB 包标识\"}},\"anyOf\":[{\"required\":[\"bundle_id\"]},{\"required\":[\"package_id\"]}]}", ODCap_uninstall_app)

OD_CAPABILITY(@"list_dir", OD_RISK_VIEW, @"列出设备目录内容（不递归）",
    @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\",\"description\":\"设备上的目录路径\"}},\"required\":[\"path\"]}", ODCap_list_dir)

OD_CAPABILITY(@"read_file", OD_RISK_VIEW, @"读取设备文件内容（默认 512 KiB，最大 4 MiB；文本优先 UTF-8，否则 base64）",
    @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\",\"description\":\"设备上的文件路径\"},\"max_bytes\":{\"type\":\"number\",\"description\":\"最多读取字节数，0 表示默认 512 KiB，上限 4 MiB\"},\"binary\":{\"type\":\"boolean\",\"description\":\"为 true 时强制返回 base64\"}},\"required\":[\"path\"]}", ODCap_read_file)

OD_CAPABILITY(@"write_file", OD_RISK_SYSTEM, @"写入设备文件（utf8 或 base64，原子替换）",
    @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\",\"description\":\"设备上的文件路径\"},\"content\":{\"type\":\"string\",\"description\":\"文件内容\"},\"encoding\":{\"type\":\"string\",\"description\":\"utf8（默认）或 base64\"}},\"required\":[\"path\",\"content\"]}", ODCap_write_file)

OD_CAPABILITY(@"get_syslog", OD_RISK_VIEW, @"实时采集设备统一日志（默认最近 60 秒、最多 500 行）",
    @"{\"type\":\"object\",\"properties\":{\"process\":{\"type\":\"string\",\"description\":\"按进程名过滤（不区分大小写包含匹配）\"},\"level\":{\"type\":\"string\",\"description\":\"all/error/fault\"},\"last_seconds\":{\"type\":\"number\",\"description\":\"采集窗口秒数，默认 60，最大 60\"},\"max_lines\":{\"type\":\"number\",\"description\":\"最多返回行数，默认 500，最大 5000\"}}}", ODCap_get_syslog)

OD_CAPABILITY(@"get_crash_logs", OD_RISK_VIEW, @"列出设备崩溃报告（.ips/.crash，按时间倒序，默认 30 条）",
    @"{\"type\":\"object\",\"properties\":{\"bundle_id\":{\"type\":\"string\",\"description\":\"按崩溃文件名前缀过滤\"},\"limit\":{\"type\":\"number\",\"description\":\"最多返回条数，默认 30\"}}}", ODCap_get_crash_logs)

OD_CAPABILITY(@"read_crash_log", OD_RISK_VIEW, @"读取指定路径的崩溃报告内容",
    @"{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\",\"description\":\"get_crash_logs 返回的报告路径\"}},\"required\":[\"path\"]}", ODCap_read_crash_log)
