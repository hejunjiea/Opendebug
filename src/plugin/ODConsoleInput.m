#import "ODConsoleInternal.h"
#import "ODRouter.h"

static NSString *tan_lastHIDRequest = nil;

BOOL tan_cmd_open(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!open"] || [raw hasPrefix:@"!open "]) {
        NSArray<NSString *> *parts = [[[raw substringFromIndex:MIN(raw.length, (NSUInteger)6)]
            componentsSeparatedByCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]]
            filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count < 1 || parts.count > 2) {
            tan_sendRsp(fd, @"用法: !open <bundleId|URL> [waitMs]（waitMs 0..10000，默认 3000；URL 含空白须百分号编码）");
            return YES;
        }
        NSString *target = parts[0];
        if ([target rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
            tan_sendRsp(fd, @"FAIL: !open 参数不能含空白；URL 请使用百分号编码");
            return YES;
        }
        NSInteger waitMs = 3000;
        if (parts.count == 2) {
            NSScanner *scanner = [NSScanner scannerWithString:parts[1]];
            NSInteger parsed = 0;
            if (![scanner scanInteger:&parsed] || !scanner.isAtEnd ||
                parsed < 0 || parsed > 10000) {
                tan_sendRsp(fd, @"FAIL: waitMs 必须是 0..10000 的整数（毫秒）");
                return YES;
            }
            waitMs = parsed;
        }
        BOOL isURL = [target rangeOfString:@":"].location != NSNotFound;
        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        __block NSNumber *acceptedResult = nil;
        __block NSString *failureText = nil;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool {
                BOOL ok = NO;
                NSString *error = nil;
                @try {
                    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
                    id workspace = workspaceClass ? [workspaceClass performSelector:@selector(defaultWorkspace)] : nil;
                    if (!workspace) {
                        error = @"LSApplicationWorkspace 不可用";
                    } else {
                        SEL selector = isURL ? NSSelectorFromString(@"openSensitiveURL:withOptions:")
                                             : NSSelectorFromString(@"openApplicationWithBundleID:");
                        if (![workspace respondsToSelector:selector]) {
                            error = isURL ? @"openSensitiveURL:withOptions: 不可用"
                                          : @"openApplicationWithBundleID: 不可用";
                        } else {
                            if (isURL) {
                                NSURL *url = [NSURL URLWithString:target];
                                if (!url) {
                                    error = @"URL 无法解析";
                                } else {
                                    ok = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(workspace, selector, url, nil);
                                }
                            } else {
                                ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, selector, target);
                            }
                            if (!ok && !error) error = [NSString stringWithFormat:@"系统拒绝打开 %@", target];
                        }
                    }
                } @catch (NSException *exception) {
                    error = [NSString stringWithFormat:@"打开 %@ 异常: %@",
                             target, exception.reason ?: exception.name];
                }
                @synchronized (done) {
                    acceptedResult = @(ok && !error);
                    failureText = error;
                }
                dispatch_semaphore_signal(done);
            }
        });
        long waited = dispatch_semaphore_wait(done,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)waitMs * NSEC_PER_MSEC));
        if (waited != 0) {
            tan_sendRsp(fd, [NSString stringWithFormat:
                @"PENDING: 打开请求在 %ldms 等待窗内未返回，可能仍在处理；用 !shot / !ps 核对", (long)waitMs]);
            return YES;
        }
        NSNumber *okValue = nil;
        NSString *failure = nil;
        @synchronized (done) {
            okValue = acceptedResult;
            failure = failureText;
        }
        if (!okValue || !okValue.boolValue) {
            tan_sendRsp(fd, [NSString stringWithFormat:@"FAIL: %@", failure ?: @"!open 无结果"]);
            return YES;
        }
        if (isURL) {
            NSString *front = tan_frontmostBundleId();
            tan_sendRsp(fd, [NSString stringWithFormat:
                @"OK: 系统已接受 URL %@；当前前台=%@（URL 落地页面无法按 bundleId 校验；用 !shot 核对）",
                target, front.length ? front : @"UNKNOWN"]);
            return YES;
        }
        NSString *front = nil;
        NSTimeInterval deadline = started + (double)waitMs / 1000.0;
        do {
            front = tan_frontmostBundleId();
            if ([front isEqualToString:target]) break;
            NSTimeInterval remain = deadline - NSProcessInfo.processInfo.systemUptime;
            if (remain <= 0) break;
            [NSThread sleepForTimeInterval:MIN(0.08, remain)];
        } while (YES);
        if ([front isEqualToString:target]) {
            tan_sendRsp(fd, [NSString stringWithFormat:
                @"OK: 已确认前台=%@（系统接受打开请求并完成前台切换）", target]);
        } else {
            tan_sendRsp(fd, [NSString stringWithFormat:
                @"ACCEPTED: 系统已接受打开请求，但 %ldms 内未确认前台（当前=%@）；用 !shot / !ps 复核",
                (long)waitMs, front.length ? front : @"UNKNOWN"]);
        }
        return YES;
    }
    return NO;
}


BOOL tan_cmd_screen(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!screen"]) {
        ODScreenSnapshot screen = ODScreenSnapshotRead();
        NSString *reason = nil;
        BOOL allowed = ODScreenSnapshotInteractionAllowed(screen, &reason);
        NSString *locked = screen.lockedKnown
            ? (screen.locked ? @"YES" : @"NO") : @"UNKNOWN";
        NSString *screenOn = screen.screenOnKnown
            ? (screen.screenOn ? @"YES" : @"NO") : @"UNKNOWN";
        NSString *lockScreenVisible = screen.lockScreenVisibleKnown
            ? (screen.lockScreenVisible ? @"YES" : @"NO") : @"UNKNOWN";
        tan_sendRsp(fd, [NSString stringWithFormat:
            @"fixed=(%.1f,%.1f %.1fx%.1f) interface=(%.1f,%.1f %.1fx%.1f)\n"
             "orientation=%@ locked=%@ lockedKnown=%@ screenOn=%@ screenOnKnown=%@\n"
             "lockScreenVisible=%@ lockScreenVisibleKnown=%@ conflict=%@\n"
             "interactionAllowed=%@ reason=%@",
            screen.fixedBounds.origin.x, screen.fixedBounds.origin.y,
            screen.fixedBounds.size.width, screen.fixedBounds.size.height,
            screen.interfaceBounds.origin.x, screen.interfaceBounds.origin.y,
            screen.interfaceBounds.size.width, screen.interfaceBounds.size.height,
            ODScreenOrientationName(screen.orientation), locked,
            screen.lockedKnown ? @"YES" : @"NO", screenOn,
            screen.screenOnKnown ? @"YES" : @"NO", lockScreenVisible,
            screen.lockScreenVisibleKnown ? @"YES" : @"NO",
            screen.stateConflict ? @"YES" : @"NO",
            allowed ? @"YES" : @"NO", reason ?: @"none"]);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_shot(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!shot"] || [raw hasPrefix:@"!shot "]) {
        NSArray *parts = [[raw componentsSeparatedByCharactersInSet:
                           [NSCharacterSet whitespaceCharacterSet]]
                          filteredArrayUsingPredicate:
                          [NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count > 2) {
            tan_sendRsp(fd, @"FAIL: !shot 只接受一个绝对路径");
            return YES;
        }
        NSString *path = parts.count == 2
            ? parts[1] : @"/tmp/ODebugShot.jpg";
        NSError *error = nil;
        NSString *saved = ODScreenCaptureJPEGToPath(path, &error);
        tan_sendRsp(fd, saved
            ? [NSString stringWithFormat:@"OK: screenshot 已保存 %@", saved]
            : [NSString stringWithFormat:@"FAIL: %@",
               error.localizedDescription ?: @"screenshot failed"]);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_hid(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!hid"] || [raw hasPrefix:@"!hid "]) {
        NSString *arg = raw.length > 4
            ? [[raw substringFromIndex:4] stringByTrimmingCharactersInSet:
               [NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        if (![arg isEqualToString:@"status"]) {
            tan_sendRsp(fd, @"用法: !hid status（只读检查触摸屏 SenderID、回退状态和最近一次提交）");
            return YES;
        }
        ODHIDManager *hid = [ODHIDManager sharedInstance];
        NSString *status = [hid statusText];
        NSString *lastRequest = nil;
        @synchronized (hid) { lastRequest = tan_lastHIDRequest; }
        if (lastRequest.length) {
            status = [status stringByAppendingFormat:@"\nlastRequest=%@", lastRequest];
        }
        tan_sendRsp(fd, status);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_touch(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!tap"] || [raw hasPrefix:@"!tap "] ||
        [raw isEqualToString:@"!swipe"] || [raw hasPrefix:@"!swipe "] ||
        [raw isEqualToString:@"!long"] || [raw hasPrefix:@"!long "] ||
        [raw isEqualToString:@"!drag"] || [raw hasPrefix:@"!drag "]) {
        NSArray *parts = [[raw componentsSeparatedByCharactersInSet:
                           [NSCharacterSet whitespaceCharacterSet]]
                          filteredArrayUsingPredicate:
                          [NSPredicate predicateWithFormat:@"length > 0"]];
        double values[7] = {0};
        if (parts.count < 3) {
            tan_sendRsp(fd, @"用法: !tap x y | !swipe x1 y1 x2 y2 [ms] [steps] | !long x y [ms] | !drag x1 y1 x2 y2 [holdMs] [moveMs] [steps]");
            return YES;
        }
        BOOL valid = YES;
        for (NSUInteger i = 1; i < parts.count && i < 8; i++) {
            NSScanner *scanner = [NSScanner scannerWithString:parts[i]];
            if (![scanner scanDouble:&values[i - 1]] || !scanner.isAtEnd ||
                !isfinite(values[i - 1])) {
                valid = NO;
                break;
            }
        }
        if (!valid) {
            tan_sendRsp(fd, @"FAIL: 坐标和时长必须是有限数字");
            return YES;
        }
        NSString *command = parts[0];
        BOOL validCount = NO;
        if ([command isEqualToString:@"!tap"]) validCount = parts.count == 3;
        else if ([command isEqualToString:@"!swipe"]) validCount = parts.count >= 5 && parts.count <= 7;
        else if ([command isEqualToString:@"!long"]) validCount = parts.count >= 3 && parts.count <= 4;
        else if ([command isEqualToString:@"!drag"]) validCount = parts.count >= 5 && parts.count <= 8;
        if (!validCount) {
            tan_sendRsp(fd, @"FAIL: 参数个数不符合命令合同");
            return YES;
        }
        ODScreenSnapshot screen = ODScreenSnapshotRead();
        CGRect fixedBounds = screen.fixedBounds;
        BOOL validPoint = ^BOOL(double x, double y) {
            return x >= 0 && y >= 0 &&
                x < fixedBounds.size.width && y < fixedBounds.size.height;
        }(values[0], values[1]);
        if ([command isEqualToString:@"!swipe"] ||
            [command isEqualToString:@"!drag"]) {
            validPoint = validPoint && ^BOOL(double x, double y) {
                return x >= 0 && y >= 0 &&
                    x < fixedBounds.size.width && y < fixedBounds.size.height;
            }(values[2], values[3]);
        }
        if (!validPoint) {
            tan_sendRsp(fd, @"BLOCKED: 坐标超出 fixedCoordinateSpace");
            return YES;
        }
        if ([command isEqualToString:@"!long"] &&
            (values[0] + 0.5 >= fixedBounds.size.width ||
             values[1] + 0.5 >= fixedBounds.size.height)) {
            tan_sendRsp(fd, @"BLOCKED: long 的生成终点超出 fixedCoordinateSpace");
            return YES;
        }
        if ([command isEqualToString:@"!swipe"] &&
            ((parts.count > 5 && (values[4] < 1 || values[4] > 30000)) ||
             (parts.count > 6 && (values[5] < 1 || values[5] > 500)))) {
            tan_sendRsp(fd, @"BLOCKED: swipe 时长必须 1..30000ms，steps 必须 1..500");
            return YES;
        }
        if ([command isEqualToString:@"!long"] &&
            parts.count > 3 && (values[2] < 1 || values[2] > 30000)) {
            tan_sendRsp(fd, @"BLOCKED: long 时长必须 1..30000ms");
            return YES;
        }
        if ([command isEqualToString:@"!drag"] &&
            ((parts.count > 5 && (values[4] < 0 || values[4] > 30000)) ||
             (parts.count > 6 && (values[5] < 0 || values[5] > 30000)) ||
             (parts.count > 7 && (values[6] < 2 || values[6] > 500)))) {
            tan_sendRsp(fd, @"BLOCKED: drag 时长必须 0..30000ms，steps 必须 2..500");
            return YES;
        }
        NSString *screenReason = nil;
        if (!ODScreenSnapshotInteractionAllowed(screen, &screenReason)) {
            tan_sendRsp(fd, [NSString stringWithFormat:
                @"BLOCKED: HID 屏幕状态门拒绝: %@", screenReason ?: @"unknown"]);
            return YES;
        }
        NSString *normalizedRequest = [parts componentsJoinedByString:@" "];
        @synchronized ([ODHIDManager sharedInstance]) {
            tan_lastHIDRequest = [normalizedRequest copy];
        }
        NSString *error = nil;
        BOOL ok = NO;
        ODHIDManager *hid = [ODHIDManager sharedInstance];
        if ([command isEqualToString:@"!tap"] && parts.count == 3) {
            ok = [hid tapAtPoint:CGPointMake(values[0], values[1]) error:&error];
        } else if ([command isEqualToString:@"!swipe"] && parts.count >= 5) {
            ok = [hid swipeFromPoint:CGPointMake(values[0], values[1])
                              toPoint:CGPointMake(values[2], values[3])
                             duration:(parts.count > 5 ? values[4] : 300)
                                steps:(parts.count > 6 ? (NSInteger)values[5] : 20)
                                error:&error];
        } else if ([command isEqualToString:@"!long"] && parts.count >= 3) {
            ok = [hid longPressAtPoint:CGPointMake(values[0], values[1])
                              duration:(parts.count > 3 ? values[2] : 500)
                                 error:&error];
        } else if ([command isEqualToString:@"!drag"] && parts.count >= 5) {
            ok = [hid dragFromPoint:CGPointMake(values[0], values[1])
                            toPoint:CGPointMake(values[2], values[3])
                       holdDuration:(parts.count > 5 ? values[4] : 500)
                       moveDuration:(parts.count > 6 ? values[5] : 300)
                              steps:(parts.count > 7 ? (NSInteger)values[6] : 20)
                              error:&error];
        } else {
            tan_sendRsp(fd, @"用法: !tap x y | !swipe x1 y1 x2 y2 [ms] [steps] | !long x y [ms] | !drag x1 y1 x2 y2 [holdMs] [moveMs] [steps]");
            return YES;
        }
        tan_sendRsp(fd, ok ? @"OK: HID 事件已提交"
                           : [NSString stringWithFormat:@"FAIL: %@", error ?: @"HID 注入失败"]);
        return YES;
    }
    return NO;
}


// 控制台手工输入：只做文本解析与旧式中文打印，注入动作走与 MCP 相同的
// input_text / press_key 能力处理函数（ODEntryConsole 按令牌信任，不受三档开关影响）。
static NSString *ODConsoleRunInputCapability(NSString *capability, NSDictionary<NSString *, id> *params) {
    ODRequest *request = [[ODRequest alloc] initWithCapability:capability
                                                        params:params
                                                     requestID:[[NSUUID UUID] UUIDString]
                                                         entry:ODEntryConsole
                                                       timeout:15.0];
    ODResult *result = [[ODRouter sharedRouter] executeRequest:request];
    return result.isSuccess ? nil : (result.message.length ? result.message : @"未知错误");
}


BOOL tan_cmd_text(int fd, NSString *raw) {
    NSString *prefix = nil;
    if ([raw isEqualToString:@"!text"] || [raw hasPrefix:@"!text "]) prefix = @"!text";
    else if ([raw isEqualToString:@"!type"] || [raw hasPrefix:@"!type "]) prefix = @"!type";
    if (!prefix) return NO;
    NSString *text = raw.length > prefix.length + 1
        ? [raw substringFromIndex:prefix.length + 1] : @"";
    if (text.length == 0) {
        tan_sendRsp(fd, @"用法: !text <文本>（向当前焦点输入，支持中英文；!type 为别名。仅输入文本，不自动回车）");
        return YES;
    }
    NSString *error = ODConsoleRunInputCapability(@"input_text", @{@"text": text});
    if (error) {
        tan_sendRsp(fd, [NSString stringWithFormat:@"❌ 输入失败：%@", error]);
    } else {
        tan_sendRsp(fd, [NSString stringWithFormat:@"✅ 已输入 %lu 个字符",
                         (unsigned long)text.length]);
    }
    return YES;
}


BOOL tan_cmd_key(int fd, NSString *raw) {
    if (!([raw isEqualToString:@"!key"] || [raw hasPrefix:@"!key "])) return NO;
    NSString *key = raw.length > 4
        ? [[raw substringFromIndex:4] stringByTrimmingCharactersInSet:
           [NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    if (key.length == 0) {
        tan_sendRsp(fd, @"用法: !key <按键名>（如 home、enter、delete、volumeUp 等，见 ODHIDManager pressKey）");
        return YES;
    }
    NSString *error = ODConsoleRunInputCapability(@"press_key", @{@"key": key});
    if (error) {
        tan_sendRsp(fd, [NSString stringWithFormat:@"❌ 按键失败：%@", error]);
    } else {
        tan_sendRsp(fd, [NSString stringWithFormat:@"✅ 已发送按键：%@", key]);
    }
    return YES;
}


BOOL tan_cmd_notify(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!notify"] || [raw hasPrefix:@"!notify "]) {
        NSString *argument = raw.length > 7
            ? [raw substringFromIndex:7] : @"";
        tan_sendRsp(fd, tan_notifyCommand(argument));
        return YES;
    }
    return NO;
}
