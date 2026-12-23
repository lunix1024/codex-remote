// 在进程主线程上离屏绘制真实窗口。仅替代 Rust 边界，不启动服务、不读取用户的连接信息。
#import "../src/host_macos.m"

static NSDictionary *pollReply;
// 记录本地开关发给服务的值，不连接 Codex，也不访问任何真实对话。
static bool dotEnabled, dotSendEnabled, recoveryEnabled;
void cr_set_recovery_enabled(bool enabled) { recoveryEnabled = enabled; }
void cr_set_dot_enabled(bool enabled) {
    NSCAssert(enabled || !dotSendEnabled, @"关闭查看前必须先撤销发送权限");
    dotEnabled = enabled;
}
void cr_set_dot_send_enabled(bool enabled) {
    NSCAssert(!enabled || dotEnabled, @"开启发送前必须先恢复查看权限");
    dotSendEnabled = enabled;
}

static void toggleDot(NSSwitch *control, BOOL on) {
    control.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    [control sendAction:control.action to:control.target];
}

char *cr_request(const char *json) {
    if (strstr(json, "\"poll\"")) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:pollReply ?: @{} options:0 error:nil];
        return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    }
    if (strstr(json, "\"validate\""))
        return strdup("{\"error\":\"端口无效\",\"field\":\"port\"}");
    if (strstr(json, "\"uploads\""))
        return strdup("{\"summary\":\"4 个附件 · 450.00 KiB\",\"days\":30,\"canClear\":true,\"directory\":\"/tmp/fixture\"}");
    return strdup("{\"host\":\"0.0.0.0\",\"port\":\"3210\",\"password\":\"example-only\"}");
}
void cr_free(char *response) { free(response); }

const uint8_t *cr_artwork(uint8_t index, size_t *length) {
    // 与生产环境一样，解码期间保持 PNG 数据有效。
    static NSData *images[5];
    NSString *name = @[@"logo", @"day", @"night", @"day-idle", @"night-idle"][index];
    NSString *path = [NSString stringWithFormat:@"assets/brand/host-%@.png", name];
    images[index] = [NSData dataWithContentsOfFile:path];
    *length = images[index].length;
    NSCAssert(*length > 0, @"缺少测试图片 %@", path);
    return images[index].bytes;
}

@implementation RemoteController (SettingsTest)
- (void)checkSettings {
    self.version = @"test";
    // Rust 测试为每次执行生成独立的程序名，其偏好域与正式应用及并发测试隔离。
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@"YES" forKey:CRRecoveryKey];
    [defaults removeObjectForKey:CRDotEnabledKey];
    [defaults removeObjectForKey:CRDotSendEnabledKey];
    cr_restore_host_permissions();
    NSAssert(!dotEnabled && !dotSendEnabled, @"新安装后 Dot 不应默认开放");
    [defaults setBool:YES forKey:CRDotEnabledKey];
    cr_restore_host_permissions();
    NSAssert(dotEnabled && !dotSendEnabled, @"升级时原有的查看权限不能扩大发送权限");
    [defaults setObject:@1 forKey:CRDotSendEnabledKey];
    cr_restore_host_permissions();
    NSAssert(dotEnabled && !dotSendEnabled, @"数字不应被当成发送授权");
    // 模拟上次明确开启过两项权限后的冷启动。回调会检查每一步的授权顺序。
    dotEnabled = false;
    [defaults removeObjectForKey:CRDotSendEnabledKey];
    [defaults setBool:YES forKey:CRDotSendEnabledKey];
    cr_restore_host_permissions();
    NSAssert(dotEnabled && dotSendEnabled, @"有效的发送授权未恢复");
    [defaults setObject:@"YES" forKey:CRDotEnabledKey];
    cr_restore_host_permissions();
    NSAssert(!dotEnabled && !dotSendEnabled && !accessPreference(CRDotSendEnabledKey),
             @"查看授权无效时还应清除旧的发送授权");
    [self buildWindow];
    [self checkQrVisibility];
    [self checkDotAccess];
    NSAssert(!recoveryEnabled, @"无效偏好不能授予远程重启权限");
    NSSwitch *repair = nil;
    for (NSView *control in _prefs.subviews) {
        if ([control isKindOfClass:NSSwitch.class] && [control.accessibilityLabel isEqual:@"允许远程修复 Codex"])
            repair = (NSSwitch *)control;
    }
    NSAssert(repair && repair.state == NSControlStateValueOff, @"缺少默认关闭的修复开关");
    [self checkDotLabel:repair];
    toggleDot(repair, YES);
    NSAssert(recoveryEnabled && !dotEnabled && !dotSendEnabled, @"修复权限必须独立生效");
    recoveryEnabled = false;
    cr_restore_host_permissions();
    NSAssert(recoveryEnabled, @"修复授权未恢复");
    toggleDot(repair, NO);
    NSAssert(!recoveryEnabled && !accessPreference(CRRecoveryKey), @"撤销未生效");
    [defaults removeObjectForKey:CRRecoveryKey];
    NSView *root = _window.contentView;
    NSArray *sizes = @[[NSValue valueWithSize:root.bounds.size],
                       [NSValue valueWithSize:_window.contentMinSize],
                       [NSValue valueWithSize:NSMakeSize(1240, 820)]];
    for (NSString *name in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        _window.appearance = [NSAppearance appearanceNamed:name];
        for (NSValue *size in sizes) {
            [_window setContentSize:size.sizeValue];
            [self showPage:CRPreferences];
            [self checkPaper:_prefs];
            [_attachmentsNav performClick:nil];
            [self checkPaper:_attachments];
            NSAssert(_attachmentsNav.isAccessibilitySelected && !_preferencesNav.isAccessibilitySelected &&
                     _retention.selectedSegment == 2 && _openUploads.enabled && _clearUploads.enabled &&
                     [_uploadSummary.stringValue containsString:@"450.00 KiB"], @"附件页未显示仓库统计和保留期");
            // 模拟异步清理，只更新附件区。扫码、连接导航和主窗口使用的连接状态应保持原样。
            NSDictionary *previous = _state;
            pollReply = @{@"uploads":@{@"days":@7, @"directory":@"/tmp/fixture", @"busy":@YES}};
            [self poll:nil];
            NSAssert(!_clearUploads.enabled && !_retention.enabled && !_refreshUploads.enabled &&
                     _state == previous && _page == CRAttachments, @"处理期间应禁用重复清理，保持原页面");
            pollReply = @{@"uploads":@{@"days":@0, @"summary":@"0 个附件 · 0 B", @"directory":@"/tmp/fixture"}};
            [self poll:nil];
            NSAssert(!_clearUploads.enabled && _retention.enabled && _retention.selectedSegment == 0 &&
                     _refreshUploads.enabled && _openUploads.enabled, @"空仓库仍应允许设置保留期和刷新");
            pollReply = nil;
            [_configNav performClick:nil];
            // 重复点击当前页不应改变高亮或丢失当前草稿。
            [_configNav performClick:nil];
            [self checkPaper:_form];
            NSAssert(_configNav.isAccessibilitySelected && !_preferencesNav.isAccessibilitySelected,
                     @"导航选中态与配置页不一致");
        }
    }
    for (NSTextField *input in @[_host, _port, _password, _visiblePassword]) {
        NSAssert(fabs(NSHeight(input.frame) - input.intrinsicContentSize.height) <= 1,
                 @"%@ 被纵向拉伸，文字会偏离中心", input.accessibilityLabel);
    }
    [self checkDraft];
}

- (void)checkDotLabel:(NSSwitch *)control {
    // 两项风险说明都必须在页面中完整可见，不能仅依靠辅助功能朗读或鼠标悬停。
    NSTextField *detail = nil;
    for (NSView *view in _prefs.subviews) {
        if ([view isKindOfClass:NSTextField.class] &&
            [((NSTextField *)view).stringValue isEqual:control.accessibilityHelp]) {
            detail = (NSTextField *)view;
            break;
        }
    }
    NSAssert(detail && NSContainsRect(_prefs.bounds, detail.frame) && NSContainsRect(_prefs.bounds, control.frame) &&
             !NSIntersectsRect(detail.frame, control.frame) &&
             [detail.cell cellSizeForBounds:detail.bounds].height <= NSHeight(detail.frame),
             @"Dot 说明被截断或遮挡");
}

- (void)checkViewing:(BOOL)viewing sending:(BOOL)sending {
    NSAssert(dotEnabled == viewing && dotSendEnabled == sending &&
             accessPreference(CRDotEnabledKey) == viewing && accessPreference(CRDotSendEnabledKey) == sending,
             @"运行时与保存的 Dot 权限不一致");
    NSAssert((_dotAccess.state == NSControlStateValueOn) == viewing &&
             (_dotSendAccess.state == NSControlStateValueOn) == sending && _dotSendAccess.enabled == viewing,
             @"Dot 开关未反映当前授权");
}

- (void)checkDotAccess {
    [self showPage:CRPreferences];
    NSAssert(_dotAccess.enabled && [_dotAccess.accessibilityLabel isEqual:@"允许远程查看 Dot"] &&
             [_dotAccess.accessibilityHelp containsString:@"所有客户端"] &&
             [_dotAccess.accessibilityHelp containsString:@"已读"], @"Dot 查看开关或权限说明缺失");
    NSAssert([_dotSendAccess.accessibilityLabel isEqual:@"允许远程发送 Dot 消息"] &&
             [_dotSendAccess.accessibilityHelp containsString:@"所有设备"] &&
             [_dotSendAccess.accessibilityHelp containsString:@"代表你"], @"Dot 发送开关或权限说明缺失");
    [self checkDotLabel:_dotAccess];
    [self checkDotLabel:_dotSendAccess];
    NSDictionary *previous = _state;
    [self checkViewing:NO sending:NO];
    // 即使收到了已禁用控件的迟到事件，也不允许单独开启发送。
    _dotSendAccess.state = NSControlStateValueOn;
    [self dotAccessChanged:_dotSendAccess];
    [self checkViewing:NO sending:NO];
    // 旧值如果是数字 1，用户明确点击开关后也必须保存为布尔值，
    // 否则本次运行看似开启，下一次启动却会把数字视为无效授权。
    [NSUserDefaults.standardUserDefaults setObject:@1 forKey:CRDotEnabledKey];
    toggleDot(_dotAccess, YES);
    [self checkViewing:YES sending:NO];
    [NSUserDefaults.standardUserDefaults setObject:@1 forKey:CRDotSendEnabledKey];
    toggleDot(_dotSendAccess, YES);
    cr_restore_host_permissions();
    [self checkViewing:YES sending:YES];
    toggleDot(_dotSendAccess, NO);
    [self checkViewing:YES sending:NO];
    toggleDot(_dotSendAccess, YES);
    toggleDot(_dotAccess, NO);
    [self checkViewing:NO sending:NO];
    toggleDot(_dotAccess, YES);
    cr_restore_host_permissions();
    [self checkViewing:YES sending:NO];
    toggleDot(_dotAccess, NO);
    NSAssert(_state == previous && _page == CRPreferences, @"变更 Dot 权限不应重启服务或切换页面");
    [NSUserDefaults.standardUserDefaults removeObjectForKey:CRDotEnabledKey];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:CRDotSendEnabledKey];
}

// 对同一块画面取样，验证地址改变时遮罩下确实没有绘出码点。避开中央锁、文字和四角线。
- (NSColor *)qrSample {
    NSBitmapImageRep *rep = [_qr bitmapImageRepForCachingDisplayInRect:_qr.bounds];
    [_qr cacheDisplayInRect:_qr.bounds toBitmapImageRep:rep];
    return [rep colorAtX:rep.pixelsWide / 4 y:rep.pixelsHigh / 4];
}

- (void)checkQrVisibility {
    // 两张不同的本地图片代替二维码，便于区分切址前后的内容，不需要真实服务或访问口令。
    NSData *first = [NSData dataWithContentsOfFile:@"assets/brand/host-logo.png"];
    NSData *second = [NSData dataWithContentsOfFile:@"assets/brand/host-night.png"];
    NSMutableDictionary *ready = [@{@"phase":@"ready", @"index":@0,
        @"addresses":@[@"http://127.0.0.1:3210/", @"http://192.0.2.1:3210/"],
        @"link":@"demo-one", @"qr":[first base64EncodedStringWithOptions:0]} mutableCopy];
    pollReply = ready;
    [self poll:nil];
    // 首次就绪只能看到可点击的遮罩。放大按钮不能响应，主按钮也不能直接打开大图。
    NSAssert(!_join.hidden && !_qr.hidden && _qr.enabled && !_qr.image && !_qrEye.hidden &&
             [_qr.accessibilityLabel isEqual:@"显示二维码"] && [_qrEye.accessibilityLabel isEqual:@"显示二维码"] &&
             _zoom.hidden && !_zoom.enabled, @"首次就绪应隐藏二维码并允许点击显示");
    NSColor *covered = [self qrSample];
    ready[@"index"] = @1;
    ready[@"link"] = @"demo-two";
    ready[@"qr"] = [second base64EncodedStringWithOptions:0];
    ready[@"update"] = @"演示更新";
    [self showPage:CRPreferences];
    [self poll:nil];
    [self showPage:CRConnection];
    NSAssert([covered isEqual:[self qrSample]] && !_qr.image && _qr.enabled && _zoom.hidden,
             @"切换地址、页面或出现更新提示不应自动揭开遮罩");
    NSAssert(!NSIntersectsRect(_qr.frame, _qrEye.frame) && NSContainsRect(_join.bounds, _qrEye.frame) &&
             NSMinY(_qrEye.frame) == NSMinY(_qr.frame) && NSMinX(_qrEye.frame) == NSMinX(_zoom.frame),
             @"眼睛应跟随扫码框右上角，不应遮挡二维码");
    NSAssert([_link isEqual:@"demo-two"] && _copyLink.enabled && _addresses.enabled,
             @"闭眼不应影响地址选择和复制目标");
    [_qr performClick:nil];
    NSAssert(_qr.enabled && !_zoom.hidden && _zoom.enabled && _qr.action == @selector(enlarge:) &&
             [_qrEye.accessibilityLabel isEqual:@"隐藏二维码"] &&
             NSEqualSizes(_qr.image.size, [[NSImage alloc] initWithData:second].size),
             @"点击遮罩应直接显示切换后的新码，再次点击才放大");

    // 已显示时切回原地址，必须同步换图，不能退回遮罩，也不能继续展示旧链接。
    ready[@"index"] = @0;
    ready[@"link"] = @"demo-one";
    ready[@"qr"] = [first base64EncodedStringWithOptions:0];
    [ready removeObjectForKey:@"update"];
    [self poll:nil];
    NSAssert(![covered isEqual:[self qrSample]] && !_zoom.hidden && _zoom.enabled &&
             [_link isEqual:@"demo-one"] && NSEqualSizes(_qr.image.size, [[NSImage alloc] initWithData:first].size),
             @"二维码显示期间切换地址应立即显示新地址的二维码");
    [_qrEye performClick:nil];
    NSAssert([covered isEqual:[self qrSample]] && !_qr.image && _qr.enabled && _zoom.hidden &&
             !_zoom.enabled && [_qrEye.accessibilityLabel isEqual:@"显示二维码"],
             @"眼睛应重新遮住二维码并清空图片，遮罩仍可点击");
    pollReply = @{@"phase":@"stopped"};
    [self poll:nil];
    NSAssert(_join.hidden && !_qr.image && _qrEye.hidden, @"停止服务时没有撤下扫码入口");
    pollReply = ready;
    [self poll:nil];
    NSAssert(!_qr.image && !_qrEye.hidden && _zoom.hidden, @"重启服务不应自动显示新码");
    [_qrEye performClick:nil];
    NSAssert(_qr.enabled && !_zoom.hidden && _zoom.enabled &&
             NSEqualSizes(_qr.image.size, [[NSImage alloc] initWithData:first].size),
             @"睁眼后应恢复当前地址的二维码和放大入口");
    ready[@"qr"] = @"";
    [self poll:nil];
    NSAssert(_qr.hidden && !_qr.enabled && _qrEye.hidden && _zoom.hidden && _copyLink.enabled,
             @"无码时只保留链接入口");
    pollReply = nil;
}

- (void)checkDraft {
    NSAssert(!_save.enabled, @"未修改时不应启用保存");
    _port.stringValue = @"0";
    [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:_port]];
    NSAssert(_save.enabled && ![self submitForm:@"validate"], @"无效端口未触发校验");
    [_reveal performClick:nil];
    NSAssert(!_visiblePassword.hidden && [_visiblePassword.stringValue isEqual:_password.stringValue],
             @"显示口令时草稿发生变化");
    _visiblePassword.stringValue = @"changed-example";
    [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                             object:_visiblePassword]];
    [self windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:_window]];
    NSAssert(_visiblePassword.hidden && !_visiblePassword.stringValue.length &&
             [_password.stringValue isEqual:@"changed-example"], @"失焦后应清除明文框并保留安全草稿");
    NSAssert([_networkHelp.stringValue isEqual:@"端口无效"], @"编辑口令不应清空端口错误");
    _port.stringValue = @"3210";
    [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:_port]];
    NSAssert(![_networkHelp.stringValue isEqual:@"端口无效"], @"修改端口后未恢复说明");

    // 恢复提示包含两行文字，从单行切换后仍应在提示区内垂直居中。
    _configuration = @{@"recovery": @YES};
    [self updateForm];
    NSAssert(NSContainsRect(_effect.superview.bounds, _effect.frame) &&
             fabs(NSMidY(_effect.frame) - NSMidY(_effect.superview.bounds)) <= 1, @"恢复提示越界");
}

- (void)checkPaper:(NSView *)page {
    NSView *root = _window.contentView;
    [root layoutSubtreeIfNeeded];
    NSAssert(!page.hidden && !_sidebar.hidden && (_form.hidden + _prefs.hidden + _attachments.hidden) == 2,
             @"设置页应只显示当前页面");
    NSAssert(NSContainsRect(root.bounds, page.frame) && !NSIntersectsRect(_sidebar.frame, page.frame),
             @"设置页越界 %@", NSStringFromRect(page.frame));
    // 从整个窗口取样才看得见侧栏绘制溢出。最右侧留白应始终与顶部同色。
    // 按位图的实际比例换算坐标，兼容普通和 Retina 屏幕。
    NSBitmapImageRep *rep = [root bitmapImageRepForCachingDisplayInRect:root.bounds];
    [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
    CGFloat scale = rep.pixelsWide / NSWidth(root.bounds);
    NSInteger x = rep.pixelsWide - round(12 * scale);
    NSColor *base = [rep colorAtX:x y:round(60 * scale)];
    NSAssert(![base isEqual:[rep colorAtX:round(10 * scale) y:round(60 * scale)]], @"没有绘制侧栏");
    for (NSInteger y = 100; y < NSHeight(root.bounds) - 20; y += 10) {
        NSColor *sample = [rep colorAtX:x y:round(y * scale)];
        NSAssert([sample isEqual:base], @"侧栏渐变越界 %@ %@ y=%ld",
                 _window.appearance.name, NSStringFromSize(root.bounds.size), (long)y);
    }
}
@end

int main(void) {
    @autoreleasepool {
        @try {
            [NSApplication sharedApplication];
            [[RemoteController new] checkSettings];
        } @catch (NSException *error) {
            fprintf(stderr, "%s\n", error.reason.UTF8String);
            return 1;
        }
    }
    return 0;
}
