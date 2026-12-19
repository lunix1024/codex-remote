// 在进程主线程上离屏绘制真实窗口。仅替代 Rust 边界，不启动服务、不读取用户的连接信息。
#import "../src/host_macos.m"

static NSDictionary *pollReply;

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
    [self buildWindow];
    [self checkQrVisibility];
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
    NSAssert(!_join.hidden && !_qr.hidden && _qr.enabled && _qr.image && !_zoom.hidden &&
             !_qrEye.hidden && [_qrEye.accessibilityLabel isEqual:@"隐藏二维码"], @"首次应能扫码和放大");
    NSColor *shown = [self qrSample];
    [_qrEye performClick:nil];
    NSColor *covered = [self qrSample];
    NSAssert(![shown isEqual:covered] && !_qr.hidden && !_qr.image && !_qr.enabled &&
             _zoom.hidden && !_zoom.enabled && [_qrEye.accessibilityLabel isEqual:@"显示二维码"],
             @"闭眼后应清空可放大的图片并显示遮罩");
    ready[@"index"] = @1;
    ready[@"link"] = @"demo-two";
    ready[@"qr"] = [second base64EncodedStringWithOptions:0];
    ready[@"update"] = @"演示更新";
    [self showPage:CRPreferences];
    [self poll:nil];
    [self showPage:CRConnection];
    NSAssert([covered isEqual:[self qrSample]] && !_qr.image && !_qr.enabled && _zoom.hidden,
             @"切换地址、页面或出现更新提示不应自动揭开遮罩");
    NSAssert(!NSIntersectsRect(_qr.frame, _qrEye.frame) && NSContainsRect(_join.bounds, _qrEye.frame) &&
             NSMinY(_qrEye.frame) == NSMinY(_qr.frame) && NSMinX(_qrEye.frame) == NSMinX(_zoom.frame),
             @"眼睛应跟随扫码框右上角，不应遮挡二维码");
    NSAssert([_link isEqual:@"demo-two"] && _copyLink.enabled && _addresses.enabled,
             @"闭眼不应影响地址选择和复制目标");
    pollReply = @{@"phase":@"stopped"};
    [self poll:nil];
    NSAssert(_join.hidden && !_qr.image && _qrEye.hidden, @"停止服务时没有撤下扫码入口");
    pollReply = ready;
    [self poll:nil];
    NSAssert(!_qr.image && !_qrEye.hidden && _zoom.hidden, @"重启服务不应自动显示新码");
    [_qrEye performClick:nil];
    NSAssert(_qr.enabled && !_zoom.hidden && _zoom.enabled &&
             NSEqualSizes(_qr.image.size, [[NSImage alloc] initWithData:second].size),
             @"睁眼后应恢复当前地址的二维码和放大入口");
    ready[@"qr"] = @"";
    [self poll:nil];
    NSAssert(_qr.hidden && _qrEye.hidden && _zoom.hidden && _copyLink.enabled, @"无码时只保留链接入口");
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
