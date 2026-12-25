#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 进程执行器注入签名：返回与 ODRunProcess 相同结构的字典（至少含 exit_code / output /
/// timed_out / truncated），启动失败返回 nil 并写 error。测试用它模拟 dpkg 与安装器。
typedef NSDictionary<NSString *, id> * _Nullable (^ODInstallProcessRunner)(
    NSString *executable, NSArray<NSString *> *arguments, NSTimeInterval timeout,
    NSUInteger maxOutputBytes, NSString * _Nullable * _Nullable error);

/// 包管理服务（仅 odebugd 使用，root 权限）：
///   · DEB：dpkg -i 安装（先复制到临时 staging 路径，结束后清理）；dpkg -r 卸载；
///          dpkg -s 判定是否已安装（exit 0 且含 "Status: install ok installed"）。
///   · IPA/TIPA：优先使用设备上已有的 /usr/bin/appinst 或 /usr/bin/ipainstaller；
///          都没有时退回 LSApplicationWorkspace installApplication:withOptions:error:
///          （先 PackageType=Customer，再空 options）。不做任何签名绕过。
///   · DEB 安装/卸载成功后默认延迟 0.8s 执行 `killall -9 SpringBoard` 让新包生效；
///          找不到 killall 视为调度失败并如实报错。
///   · 应用卸载经 LSApplicationWorkspace uninstallApplication:withOptions:，随后最多 10s
///          轮询 isApplicationInstalled: 确认卸载完成。
@interface ODDaemonInstallService : NSObject

@property (nonatomic, copy, nullable) NSString *dpkgPath;          // nil → 解析 /usr/bin/dpkg
@property (nonatomic, copy, nullable) NSString *ipaInstallerPath;  // nil → 探测 appinst / ipainstaller
@property (nonatomic, copy, nullable) NSString *killallPath;       // nil → 解析 /usr/bin/killall 或 /bin/killall
@property (nonatomic, copy, nullable) NSString *stagingDirectory;  // nil → /var/tmp
@property (nonatomic, assign) BOOL schedulesSpringBoardRestart;    // 默认 YES
@property (nonatomic, assign) NSTimeInterval restartDelay;         // <=0 → 0.8
@property (nonatomic, assign) NSTimeInterval uninstallPollTimeout; // <=0 → 10.0
@property (nonatomic, assign) NSTimeInterval uninstallPollInterval;// <=0 → 0.25

@property (nonatomic, copy, nullable) ODInstallProcessRunner processRunner; // nil → ODRunProcess(合并 stderr)
/// 可选注入：安装 IPA 到 resolvedPath，成功返回 payload（非 nil），失败返回 nil 并写 error。
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> * _Nullable (^applicationInstaller)(
    NSString *resolvedPath, NSString * _Nullable * _Nullable error);
/// 可选注入：查询 bundleId 是否仍安装。
@property (nonatomic, copy, nullable) BOOL (^installedApplicationChecker)(NSString *bundleId);
/// 可选注入：请求卸载 bundleId，返回是否被接受。
@property (nonatomic, copy, nullable) BOOL (^applicationUninstaller)(NSString *bundleId, NSString * _Nullable * _Nullable error);
/// 可选注入：SpringBoard 重启调度（默认 dispatch_after 后跑 killall -9 SpringBoard）。
@property (nonatomic, copy, nullable) void (^restartScheduler)(NSTimeInterval delay, NSString *killallPath);

+ (instancetype)sharedService;

/// 安装 .deb / .ipa / .tipa。成功返回 @{package_kind, path, resolved_path, installer}。
- (nullable NSDictionary<NSString *, id> *)installPackageAtPath:(NSString *)path
                                                          error:(NSString * _Nullable * _Nullable)error;

/// 卸载 bundle id。若未被识别为已安装应用，则按旧工具语义把它当作 DEB 包标识交给 dpkg -r。
- (nullable NSDictionary<NSString *, id> *)uninstallBundleIdentifier:(NSString *)bundleId
                                                                error:(NSString * _Nullable * _Nullable)error;

/// 卸载 DEB 包（校验标识安全 → dpkg -s → dpkg -r → 再查 → 调度重启）。
- (nullable NSDictionary<NSString *, id> *)uninstallPackageIdentifier:(NSString *)packageID
                                                                error:(NSString * _Nullable * _Nullable)error;

@end

/// DEB 包标识校验：1..128 字节；首字符 ASCII 字母/数字；其余允许 ASCII 字母/数字与 + - .。
FOUNDATION_EXPORT BOOL ODInstallPackageIDIsSafe(NSString * _Nullable packageID);

NS_ASSUME_NONNULL_END
