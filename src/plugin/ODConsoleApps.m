#import "ODConsoleInternal.h"

static void _hideIconWithBundleId(NSString *bid, id allIcons, void(^reply)(NSString *));
static void _showIconWithReply(void(^reply)(NSString *));

BOOL tan_cmd_icons(int fd, NSString *raw) {
    if ([raw hasPrefix:@"!icons"]) {
        NSArray *parts = [[raw substringFromIndex:7] componentsSeparatedByString:@" "];
        parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        id iconCtrl = [NSClassFromString(@"SBIconController") valueForKey:@"sharedInstance"];
        if (!iconCtrl) { tan_sendRsp(fd, @"无 SBIconController"); return YES; }
        id rootFolder = [iconCtrl valueForKeyPath:@"model.rootFolder"];
        if (!rootFolder) { tan_sendRsp(fd, @"无 rootFolder"); return YES; }
        id allIcons = [rootFolder valueForKey:@"allIcons"];
        if (parts.count >= 2 && [parts[0] isEqualToString:@"hide"]) {
            _hideIconWithBundleId(parts[1], allIcons, ^(NSString *r) { tan_sendRsp(fd, r); });
        } else if (parts.count >= 2 && [parts[0] isEqualToString:@"show"]) {
            _showIconWithReply(^(NSString *r) { tan_sendRsp(fd, r); });
        } else {
            // 构建 bundleId → 显示名 映射（文本控制台显示不了图片，用 emoji + 名字代替图标）
            NSMutableDictionary *names = [NSMutableDictionary dictionary];
            @try {
                id workspace = [NSClassFromString(@"LSApplicationWorkspace") valueForKey:@"defaultWorkspace"];
                id apps = [workspace valueForKey:@"allInstalledApplications"];
                for (id app in apps) {
                    id b = [app valueForKey:@"applicationIdentifier"];
                    id n = [app valueForKey:@"localizedName"];
                    if ([b isKindOfClass:[NSString class]] && [b length]) {
                        names[b] = [n isKindOfClass:[NSString class]] ? n : @"?";
                    }
                }
            } @catch (NSException *e) {}
            NSMutableString *result = [NSMutableString string];
            for (id icon in allIcons) {
                NSString *bid = [icon valueForKey:@"applicationBundleID"];
                if ([bid isKindOfClass:[NSString class]] && bid.length) {
                    NSString *name = [names objectForKey:bid] ?: @"?";
                    [result appendFormat:@"📱 %@\t%@\n", bid, name];
                }
            }
            tan_sendRsp(fd, result.length ? result : @"(无图标)");
        }
        return YES;
    }
    return NO;
}


BOOL tan_cmd_plist(int fd, NSString *raw) {
    if ([raw hasPrefix:@"!plist"]) {
        NSArray *parts = [[raw substringFromIndex:7] componentsSeparatedByString:@" "];
        parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count >= 2 && [parts[0] isEqualToString:@"read"]) {
            NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:parts[1]];
            tan_sendRsp(fd, dict ? [NSString stringWithFormat:@"%@", dict] : @"文件不存在或非 plist");
        } else if (parts.count >= 4 && [parts[0] isEqualToString:@"write"]) {
            NSString *path = parts[1]; NSString *key = parts[2]; NSString *val = parts[3];
            NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path];
            if (!dict) dict = [NSMutableDictionary dictionary];
            dict[key] = val;
            BOOL ok = [dict writeToFile:path atomically:YES];
            tan_sendRsp(fd, ok ? @"已写入" : @"写入失败");
        } else {
            tan_sendRsp(fd, @"用法: !plist read <path>  |  !plist write <path> <key> <value>");
        }
        return YES;
    }
    return NO;
}


BOOL tan_cmd_apps(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!apps"] || [raw hasPrefix:@"!apps "]) {
        NSMutableString *r = [NSMutableString string];
        NSInteger sysCount = 0, userCount = 0;
        @try {
            id workspace = [NSClassFromString(@"LSApplicationWorkspace") valueForKey:@"defaultWorkspace"];
            id apps = [workspace valueForKey:@"allInstalledApplications"];
            for (id app in apps) {
                NSString *bid = [app valueForKey:@"applicationIdentifier"];
                if (![bid isKindOfClass:[NSString class]] || bid.length == 0) continue;
                NSString *name = [app valueForKey:@"localizedName"];
                // 系统/用户判断：优先 applicationType（LSApplicationRecord 无 isSystemApplication 键会崩）
                BOOL isSys = NO;
                @try {
                    id appType = [app valueForKey:@"applicationType"];
                    if ([appType isKindOfClass:[NSString class]]) isSys = [appType isEqualToString:@"System"];
                } @catch (NSException *e) {
                    @try { isSys = [[app valueForKey:@"isSystemApplication"] boolValue]; } @catch (NSException *e2) {}
                }
                if (isSys) sysCount++; else userCount++;
                // 图标标识 + 颜色：系统应用 ⚙️绿色，用户应用 📱黄色
                NSString *icon = isSys ? @"⚙️" : @"📱";
                NSString *color = isSys ? @"\033[32m" : @"\033[33m";
                NSString *tag = isSys ? @"[系统]" : @"[用户]";
                [r appendFormat:@"%@%@ %@ %@\t%@\033[0m\n",
                    color, icon, tag, bid, [name isKindOfClass:[NSString class]] ? name : @"?"];
            }
        } @catch (NSException *e) {
            tan_sendRsp(fd, [NSString stringWithFormat:@"读取失败: %@", e.reason]);
            return YES;
        }
        tan_sendRsp(fd, [NSString stringWithFormat:@"共 %ld 个 App（系统 %ld / 用户 %ld）:\n%@",
            (long)(sysCount + userCount), (long)sysCount, (long)userCount, r]);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_bundle(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!bundle"] || [raw hasPrefix:@"!bundle "]) {
        NSString *bid = [raw hasPrefix:@"!bundle "] ? [[raw substringFromIndex:8] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
        if (bid.length == 0) { tan_sendRsp(fd, @"用法: !bundle <bundleId>，如 !bundle tv.danmaku.bilianime"); return YES; }

        // 复用 !apps 的遍历方式找 proxy（applicationProxyForIdentifier: 在这个环境可能不可用）
        id proxy = nil;
        @try {
            id workspace = [NSClassFromString(@"LSApplicationWorkspace") valueForKey:@"defaultWorkspace"];
            id apps = [workspace valueForKey:@"allInstalledApplications"];
            for (id app in apps) {
                id b = [app valueForKey:@"applicationIdentifier"];
                if ([b isKindOfClass:[NSString class]] && [b isEqualToString:bid]) { proxy = app; break; }
            }
        } @catch (NSException *e) {}
        if (!proxy) { tan_sendRsp(fd, tan_clr(CLR_RED, [NSString stringWithFormat:@"未找到 App: %@", bid])); return YES; }

        // 逐项 @try 保护读取（不同 iOS 的 proxy 键可能缺失，缺失显示 ?）
        NSMutableString *r = [NSMutableString string];
        NSArray *pairs = @[
            @[@"bundleId", @"applicationIdentifier"],
            @[@"显示名", @"localizedName"],
            @[@"版本", @"shortVersionString"],
            @[@"Build", @"bundleVersion"],
            @[@"可执行文件", @"executableName"],
        ];
        for (NSArray *pair in pairs) {
            NSString *v = @"?";
            @try { id val = [proxy valueForKey:pair[1]]; if (val) v = [NSString stringWithFormat:@"%@", val]; } @catch (NSException *e) {}
            [r appendFormat:@"%@: %@\n", pair[0], v];
        }
        @try {
            id url = [proxy valueForKey:@"bundleURL"];
            if ([url isKindOfClass:[NSURL class]]) [r appendFormat:@"可执行路径: %@\n", [url path]];
        } @catch (NSException *e) {}
        @try {
            id ent = [proxy valueForKey:@"entitlements"];
            if ([ent isKindOfClass:[NSDictionary class]] && [ent count]) {
                [r appendFormat:@"权限 (%ld 项):\n", (long)[ent count]];
                for (NSString *k in ent) [r appendFormat:@"  %@ = %@\n", k, ent[k]];
            } else {
                [r appendString:@"权限: (无)\n"];
            }
        } @catch (NSException *e) { [r appendString:@"权限: (读取失败)\n"]; }
        tan_sendRsp(fd, r);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_icon(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!icon"] || [raw hasPrefix:@"!icon "]) {
        NSString *bid = [raw hasPrefix:@"!icon "] ? [[raw substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
        if (bid.length == 0) { tan_sendRsp(fd, @"用法: !icon <bundleId>，如 !icon tv.danmaku.bilianime"); return YES; }
        id proxy = nil;
        @try {
            id workspace = [NSClassFromString(@"LSApplicationWorkspace") valueForKey:@"defaultWorkspace"];
            id apps = [workspace valueForKey:@"allInstalledApplications"];
            for (id app in apps) {
                id b = [app valueForKey:@"applicationIdentifier"];
                if ([b isKindOfClass:[NSString class]] && [b isEqualToString:bid]) { proxy = app; break; }
            }
        } @catch (NSException *e) {}
        if (!proxy) { tan_sendRsp(fd, tan_clr(CLR_RED, [NSString stringWithFormat:@"未找到 App: %@", bid])); return YES; }

        // 循环尝试多个 variant（1-6），只接受真正的 PNG（magic 校验）
        // ⚠️ iconDataForVariant: 参数是值类型 NSUInteger，必须用 objc_msgSend 传整数（performSelector 传 NSNumber 会错）
        NSData *iconData = nil;
        int usedVariant = 0;
        for (int v = 1; v <= 6 && iconData.length == 0; v++) {
            NSData *d = nil;
            @try {
                d = ((NSData *(*)(id, SEL, NSUInteger))objc_msgSend)(proxy, @selector(iconDataForVariant:), (NSUInteger)v);
            } @catch (NSException *e) {}
            if (d.length > 8 && memcmp(d.bytes, "\x89PNG", 4) == 0) { iconData = d; usedVariant = v; }
        }
        if (!iconData.length) {   // fallback：从 Info.plist 的 CFBundleIcons 读图标文件
            @try {
                id url = [proxy valueForKey:@"bundleURL"];
                NSBundle *bundle = [NSBundle bundleWithURL:url];
                NSDictionary *primary = bundle.infoDictionary[@"CFBundleIcons"][@"CFBundlePrimaryIcon"];
                NSArray *files = primary[@"CFBundleIconFiles"];
                if (!files && primary[@"CFBundleIconName"]) files = @[primary[@"CFBundleIconName"]];
                for (NSString *f in files ?: @[@"AppIcon", @"AppIcon60x60@2x"]) {
                    NSString *p = [bundle pathForResource:f ofType:nil];
                    if (p && [[NSFileManager defaultManager] fileExistsAtPath:p]) {
                        NSData *d = [NSData dataWithContentsOfFile:p];
                        if (d.length > 8 && memcmp(d.bytes, "\x89PNG", 4) == 0) { iconData = d; break; }
                    }
                }
            } @catch (NSException *e) {}
        }
        NSLog(@"[TANConsole] !icon %@ 取到 %lu 字节 PNG=%d variant=%d",
            bid, (unsigned long)iconData.length,
            iconData.length > 8 && memcmp(iconData.bytes, "\x89PNG", 4) == 0,
            usedVariant);
        if (!iconData.length) { tan_sendRsp(fd, tan_clr(CLR_RED, @"无法获取图标数据")); return YES; }

        // iTerm2 imgcat：ESC]1337;File=name=xx.png;size=N;inline=1;base64:<data>BEL
        NSString *b64 = [iconData base64EncodedStringWithOptions:0];
        NSString *imgcat = [NSString stringWithFormat:@"\033]1337;File=name=%@.png;size=%lu;inline=1;base64:%@\a",
            bid, (unsigned long)iconData.length, b64];
        tan_sendRsp(fd, imgcat);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_dump(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!dump"] || [raw hasPrefix:@"!dump "]) {
        NSString *bid = [raw hasPrefix:@"!dump "] ? [[raw substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
        if (bid.length == 0) {
            tan_sendRsp(fd, @"!dump 用法:\n"
                @"  ① dump App:   !dump <bundleId>\n"
                @"     结果 → App 容器 tmp/classdump_<bundleId>/（每类一个 .txt，自动拉取到电脑）\n"
                @"  ② dump 插件:  !dump <插件.dylib路径>\n"
                @"     例: !dump /var/jb/Library/MobileSubstrate/DynamicLibraries/Open.dylib\n"
                @"     结果 → /tmp/classdump_<插件名>.txt（自动拉取到电脑）\n"
                @"  插件目录: !ls /var/jb/Library/MobileSubstrate/DynamicLibraries/\n"
                @"  注意: 插件 dylib 必须已被注入当前进程（插件 dump 看 SpringBoard 已加载的插件）");
            return YES;
        }

        // dylib 路径：在 SpringBoard 进程内直接 dump 该插件 dylib 的类（镜像路径精确匹配）
        if ([bid hasSuffix:@".dylib"] || [bid hasPrefix:@"/"]) {
            NSString *dylibPath = bid;
            NSString *dylibName = [dylibPath lastPathComponent];   // TrollOpenJB.dylib
            NSString *dylibBase = [dylibName stringByDeletingPathExtension];  // TrollOpenJB
            // 每类一个文件：用 NSTemporaryDirectory() 拿真实容器 tmp 路径（/tmp、/var/mobile 都被越狱重定向，SSH 看不到）
            NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"classdump_%@", dylibBase]];
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm removeItemAtPath:dir error:nil];
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            NSInteger count = 0;
            NSMutableArray *classNames = [NSMutableArray array];
            unsigned int total = 0;
            Class *classes = objc_copyClassList(&total);
            if (classes) {
                for (unsigned int i = 0; i < total; i++) {
                    @try {
                        const char *img = class_getImageName(classes[i]);
                        if (img) {
                            NSString *imgStr = [NSString stringWithUTF8String:img];
                            // 精确路径 或 文件名后缀匹配（兼容容器/逻辑路径差异）
                            if ([imgStr isEqualToString:dylibPath] || [imgStr hasSuffix:dylibName]) {
                                NSString *clsName = NSStringFromClass(classes[i]);
                                [classNames addObject:clsName];
                                NSString *file = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.txt", clsName]];
                                [tan_classDumpString(classes[i]) writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
                                count++;
                            }
                        }
                    } @catch (NSException *e) {}
                }
                free(classes);
            }
            // 直接返回类名列表（不用找文件），方便下一步 !class / 动态调用
            tan_sendRsp(fd, [NSString stringWithFormat:@"已 dump %ld 个类（文件 → %@/）\n===== 类名列表 =====\n%@",
                (long)count, dir, [classNames componentsJoinedByString:@"\n"]]);
            return YES;
        }

        // 广播 dumpClasses，轮询扫描 App 容器 tmp 找 classdump 文件（SpringBoard 有权限读 App 容器）
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFSTR("com.tanyou.open/dumpClasses"), NULL, NULL, YES);

        BOOL found = NO;
        NSFileManager *fm = [NSFileManager defaultManager];
        for (int i = 0; i < 30 && !found; i++) {
            sleep(1);
            @try {
                NSArray *uuids = [fm contentsOfDirectoryAtPath:@"/var/mobile/Containers/Data/Application" error:nil];
                for (NSString *uuid in uuids) {
                    NSString *dir = [NSString stringWithFormat:@"/var/mobile/Containers/Data/Application/%@/tmp/classdump_%@", uuid, bid];
                    if ([fm fileExistsAtPath:dir]) {
                        found = YES;
                        NSArray *files = [fm contentsOfDirectoryAtPath:dir error:nil];
                        tan_sendRsp(fd, [NSString stringWithFormat:@"已 dump %lu 个类 → %@/（odebug.sh 会自动拉取到电脑）",
                            (unsigned long)files.count, dir]);
                        return YES;
                    }
                }
            } @catch (NSException *e) {}
        }
        tan_sendRsp(fd, tan_clr(CLR_RED, @"等待 App dump 超时（App 可能未在前台/未注入，先打开它再试）"));
        return YES;
    }
    return NO;
}


static BOOL tan_removeIconRecursive(NSMutableArray *lists, NSString *bid) {
    BOOL found = NO;
    for (id pageObj in lists) {
        if (![pageObj isKindOfClass:[NSMutableArray class]]) continue;
        NSMutableArray *page = pageObj;
        NSMutableArray *rm = [NSMutableArray array];
        for (id icon in page) {
            NSString *iBid = nil;
            if ([icon isKindOfClass:[NSDictionary class]]) iBid = [icon valueForKey:@"bundleIdentifier"] ?: [icon valueForKey:@"displayIdentifier"];
            else if ([icon isKindOfClass:[NSString class]]) iBid = icon;
            if (iBid && [iBid isEqualToString:bid]) { [rm addObject:icon]; found = YES; }
        }
        [page removeObjectsInArray:rm];
        // 递归文件夹（NSDictionary 里嵌套的 iconLists）
        for (id icon in page) {
            if ([icon isKindOfClass:[NSDictionary class]]) {
                id sub = [icon valueForKey:@"iconLists"];
                if ([sub isKindOfClass:[NSMutableArray class]]) {
                    if (tan_removeIconRecursive(sub, bid)) found = YES;
                }
            }
        }
    }
    return found;
}

static void _hideIconWithBundleId(NSString *bid, id allIcons, void(^reply)(NSString *)) {
    NSString *path = @"/var/mobile/Library/SpringBoard/IconState.plist";
    NSMutableDictionary *plist = [NSMutableDictionary dictionaryWithContentsOfFile:path];
    if (!plist) { reply(@"无法读取 IconState.plist"); return; }
    NSMutableArray *lists = [plist valueForKey:@"iconLists"];
    BOOL found = NO;
    if ([lists isKindOfClass:[NSMutableArray class]]) {
        found = tan_removeIconRecursive(lists, bid);
    }
    if (found) {
        NSString *backup = @"/tmp/IconState_backup.plist";
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:backup]) [fm copyItemAtPath:path toPath:backup error:nil];
        [plist writeToFile:path atomically:YES];
        NSString *path2 = @"/var/mobile/Library/SpringBoard/DesiredIconState.plist";
        NSMutableDictionary *plist2 = [NSMutableDictionary dictionaryWithContentsOfFile:path2];
        if (plist2) {
            NSMutableArray *lists2 = [plist2 valueForKey:@"iconLists"];
            if ([lists2 isKindOfClass:[NSMutableArray class]]) {
                tan_removeIconRecursive(lists2, bid);
                [plist2 writeToFile:path2 atomically:YES];
            }
        }
        reply([NSString stringWithFormat:@"已隐藏 %@（已备份到 /tmp，重启生效）", bid]);
    } else {
        reply(@"未找到该图标在布局中");
    }
}

/// 从备份恢复桌面图标
static void _showIconWithReply(void(^reply)(NSString *)) {
    NSString *backup = @"/tmp/IconState_backup.plist";
    NSString *path = @"/var/mobile/Library/SpringBoard/IconState.plist";
    NSString *path2 = @"/var/mobile/Library/SpringBoard/DesiredIconState.plist";
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:backup]) {
        [fm copyItemAtPath:backup toPath:path error:nil];
        [fm copyItemAtPath:backup toPath:path2 error:nil];
        reply(@"已恢复桌面布局备份（重启 SpringBoard 后生效）");
    } else {
        reply(@"没有找到备份文件 /tmp/IconState_backup.plist");
    }
}
