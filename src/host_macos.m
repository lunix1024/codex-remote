// AppKit 只负责展示和收集输入。连接、口令、二维码与配置校验由 Rust 主机统一处理。
#import <AppKit/AppKit.h>
#import <ServiceManagement/ServiceManagement.h>

extern char *cr_request(const char *json);
extern void cr_free(char *response);

// 仅在主线程同步交换 JSON，不把完整链接或配置写入偏好、日志或进程参数。
static NSDictionary *request(NSDictionary *command) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:command options:0 error:nil];
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    char *response = json ? cr_request(json.UTF8String) : NULL;
    if (response) {
        NSData *reply = [NSData dataWithBytes:response length:strlen(response)];
        cr_free(response);
        id result = [NSJSONSerialization JSONObjectWithData:reply options:0 error:nil];
        if ([result isKindOfClass:NSDictionary.class]) return result;
    }
    return @{@"error": @"主机没有返回有效的响应。"};
}

static NSAlert *dialog(NSString *title, NSString *message, NSString *first, NSString *second) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = message;
    [alert addButtonWithTitle:first];
    if (second) [alert addButtonWithTitle:second];
    return alert;
}

static NSTextField *label(NSView *parent, NSRect frame, NSString *text) {
    NSTextField *field = [NSTextField wrappingLabelWithString:text];
    field.frame = frame;
    [parent addSubview:field];
    return field;
}

// 按显示器的实际缩放比例绘制，保留双环原色，不让菜单栏按单色模板着色。
static NSImage *brandIcon(NSImage *source, CGFloat size) {
    NSImage *icon = [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO
        drawingHandler:^BOOL(NSRect rect) {
            CGFloat radius = size * 0.22;
            [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] addClip];
            [source drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                      fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
            return YES;
        }];
    icon.template = NO;
    icon.accessibilityDescription = @"Codex Remote";
    return icon;
}

@interface RemoteController : NSObject <NSApplicationDelegate, NSWindowDelegate> {
    NSWindow *_window;
    NSStatusItem *_item;
    NSMenuItem *_menuStatus;
    NSTextField *_status, *_detail, *_hint;
    NSButton *_service, *_qr, *_copyLink, *_custom, *_login, *_settings;
    NSPopUpButton *_addresses;
    NSString *_link, *_customAddress;
    BOOL _active, _quitting;
}
@property BOOL tray;
@property(strong) NSImage *brand;
@end

@implementation RemoteController

- (void)buildMenus {
    NSMenu *main = [NSMenu new];
    NSMenu *app = [[NSMenu alloc] initWithTitle:@"Codex Remote"];
    [main addItemWithTitle:app.title action:NULL keyEquivalent:@""].submenu = app;
    [app addItemWithTitle:@"连接设置…" action:@selector(settings:) keyEquivalent:@","].target = self;
    [app addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"退出 Codex Remote" action:@selector(terminate:) keyEquivalent:@"q"];
    // 自建菜单时必须保留文本框的标准编辑快捷键。
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"编辑"];
    [main addItemWithTitle:edit.title action:NULL keyEquivalent:@""].submenu = edit;
    [edit addItemWithTitle:@"撤销" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"重做" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSApp.mainMenu = main;

    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _item.button.image = brandIcon(_brand, 18);
    NSMenu *menu = [NSMenu new];
    _menuStatus = [menu addItemWithTitle:@"Codex Remote" action:NULL keyEquivalent:@""];
    [menu addItemWithTitle:@"显示连接窗口" action:@selector(show:) keyEquivalent:@""].target = self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出 Codex Remote" action:@selector(terminate:) keyEquivalent:@"q"];
    _item.menu = menu;
}

- (NSButton *)button:(NSString *)title action:(SEL)action frame:(NSRect)frame {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.frame = frame;
    [_window.contentView addSubview:button];
    return button;
}

- (void)buildWindow {
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 448, 508)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"Codex Remote";
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    [_window center];
    NSView *view = _window.contentView;
    NSImageView *icon = [NSImageView imageViewWithImage:brandIcon(_brand, 40)];
    icon.frame = NSMakeRect(22, 448, 40, 40);
    [view addSubview:icon];
    _status = label(view, NSMakeRect(72, 451, 230, 28), @"正在启动…");
    _status.font = [NSFont systemFontOfSize:19 weight:NSFontWeightSemibold];
    _service = [self button:@"停止服务" action:@selector(toggle:) frame:NSMakeRect(316, 451, 114, 32)];
    _service.enabled = NO;

    _qr = [self button:@"" action:@selector(enlarge:) frame:NSMakeRect(104, 190, 240, 240)];
    _qr.bordered = NO;
    _qr.imagePosition = NSImageOnly;
    _qr.imageScaling = NSImageScaleProportionallyUpOrDown;
    _qr.accessibilityLabel = @"放大连接二维码";
    _qr.hidden = YES;
    _detail = label(view, NSMakeRect(42, 203, 364, 126), @"正在连接桌面…");
    _detail.alignment = NSTextAlignmentCenter;
    _hint = label(view, NSMakeRect(20, 155, 408, 20), @"");
    _hint.alignment = NSTextAlignmentCenter;
    _hint.textColor = NSColor.secondaryLabelColor;
    _addresses = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(20, 113, 293, 30) pullsDown:NO];
    _addresses.target = self;
    _addresses.action = @selector(selectAddress:);
    _addresses.autoenablesItems = NO;
    _addresses.accessibilityLabel = @"手机访问地址";
    [view addSubview:_addresses];
    _custom = [self button:@"自定义地址…" action:@selector(custom:) frame:NSMakeRect(316, 112, 114, 32)];
    _copyLink = [self button:@"复制连接链接" action:@selector(copyLink:) frame:NSMakeRect(18, 73, 412, 32)];
    _copyLink.bezelColor = NSColor.controlAccentColor;
    _addresses.enabled = _custom.enabled = _copyLink.enabled = NO;

    NSBox *line = [[NSBox alloc] initWithFrame:NSMakeRect(24, 56, 400, 1)];
    line.boxType = NSBoxSeparator;
    [view addSubview:line];
    if ([NSBundle.mainBundle.bundlePath.pathExtension isEqualToString:@"app"]) {
        _login = [NSButton checkboxWithTitle:@"登录时打开" target:self action:@selector(login:)];
        _login.frame = NSMakeRect(22, 15, 180, 26);
        [view addSubview:_login];
        [self refreshLogin];
    }
    _settings = [self button:@"连接设置…" action:@selector(settings:) frame:NSMakeRect(193, 11, 114, 32)];
    [self button:@"收起到菜单栏" action:@selector(hide:) frame:NSMakeRect(306, 11, 124, 32)];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self buildMenus];
    [self buildWindow];
    NSAppleEventDescriptor *event = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    if (!_tray && [event paramDescriptorForKeyword:keyAEPropData].enumCodeValue != keyAELaunchedAsLogInItem)
        [self show:nil];
    [self send:@{@"action": @"start"}];
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.2 target:self
                       selector:@selector(poll:) userInfo:nil repeats:YES];
    timer.tolerance = 0.05;
}

- (void)show:(id)sender {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSRunningApplication.currentApplication activateWithOptions:NSApplicationActivateAllWindows];
    [_window makeKeyAndOrderFront:nil];
}

- (void)hide:(id)sender {
    [_window orderOut:nil];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    [self hide:nil];
    return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    [self show:nil];
    return NO;
}

- (void)send:(NSDictionary *)command {
    NSString *error = request(command)[@"error"];
    if (error) [dialog(@"操作未完成", error, @"好", nil) runModal];
    [self poll:nil];
}

- (void)toggle:(id)sender {
    [self send:@{@"action": _active ? @"stop" : @"start"}];
}

- (void)poll:(NSTimer *)timer {
    NSDictionary *state = request(@{@"action": @"poll"});
    NSString *phase = state[@"phase"];
    if (!phase) return;
    if ([phase isEqual:@"quit"]) {
        [timer invalidate];
        [NSApp replyToApplicationShouldTerminate:YES];
        return;
    }
    if (_quitting) return;
    NSString *message = state[@"message"] ?: @"";
    BOOL ready = [phase isEqual:@"ready"];
    BOOL busy = [phase isEqual:@"starting"] || [phase isEqual:@"confirm"];
    _active = ready || busy;
    _service.enabled = ![phase isEqual:@"stopping"];
    _service.title = _active ? @"停止服务" : @"启动服务";
    _settings.enabled = _service.enabled && !busy;
    _status.stringValue = @{@"starting": @"正在连接…", @"ready": @"服务已就绪",
        @"stopping": @"正在停止…", @"stopped": @"服务已停止", @"error": @"连接失败",
        @"confirm": @"等待确认"}[phase] ?: @"";
    _status.textColor = ready ? NSColor.systemGreenColor :
        ([phase isEqual:@"error"] ? NSColor.systemRedColor : NSColor.labelColor);
    _menuStatus.title = [@"Codex Remote · " stringByAppendingString:_status.stringValue];
    _item.button.toolTip = _menuStatus.title;

    _link = state[@"link"];
    _customAddress = state[@"custom"];
    [_addresses removeAllItems];
    // NSPopUpButton 会合并同名项，区分重复的自定义地址以保留服务提供的索引。
    for (NSString *address in state[@"addresses"])
        [_addresses addItemWithTitle:[_addresses itemWithTitle:address] ?
            [address stringByAppendingString:@"（自定义）"] : address];
    if (ready) [_addresses selectItemAtIndex:[state[@"index"] integerValue]];
    _addresses.enabled = _custom.enabled = ready;
    _copyLink.enabled = ready && _link.length;
    _copyLink.title = @"复制连接链接";
    NSData *image = ready ? [[NSData alloc] initWithBase64EncodedString:state[@"qr"] options:0] : nil;
    _qr.image = image.length ? [[NSImage alloc] initWithData:image] : nil;
    _qr.hidden = !_qr.image;
    _detail.hidden = !_qr.hidden;
    _detail.stringValue = ready ? @"二维码暂不可用，请复制连接链接。" : message;
    _hint.stringValue = _qr.hidden ? @"" : @"选择手机能访问的地址，在安卓端扫码连接。点击二维码可放大。";

    if ([phase isEqual:@"confirm"]) {
        [self show:nil];
        BOOL optional = [state[@"optional"] boolValue];
        NSString *warning = [message stringByAppendingString:
            @"\n\n重启会关闭 Codex App 或包含 Codex 的 ChatGPT 窗口，可能中断正在执行的任务。请先确认任务可以停止。"];
        NSAlert *alert = dialog(@"要重启桌面应用吗？", warning, optional ? @"继续使用原连接" : @"取消", @"确认重启");
        alert.alertStyle = NSAlertStyleWarning;
        alert.buttons.lastObject.hasDestructiveAction = YES;
        // Return 保留当前桌面，重启按钮不分配快捷键。
        alert.buttons.firstObject.keyEquivalent = @"\r";
        alert.buttons.lastObject.keyEquivalent = @"";
        BOOL allow = [alert runModal] == NSAlertSecondButtonReturn;
        if (!_quitting) [self send:@{@"action": @"confirm", @"allow": @(allow)}];
    }
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (!_quitting) {
        NSString *error = request(@{@"action": @"quit"})[@"error"];
        if (error) {
            [dialog(@"暂时无法退出", error, @"好", nil) runModal];
            return NSTerminateCancel;
        }
        _quitting = YES;
        // AppKit 等待终止答复时运行模态循环，常规刷新计时器此时不会触发。
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.1 target:self selector:@selector(poll:)
                                               userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSModalPanelRunLoopMode];
    }
    return NSTerminateLater;
}

- (void)selectAddress:(id)sender {
    [self send:@{@"action": @"select", @"index": @(_addresses.indexOfSelectedItem)}];
}

- (void)copyLink:(id)sender {
    if (!_link.length) return;
    NSPasteboard *clipboard = NSPasteboard.generalPasteboard;
    [clipboard clearContents];
    _copyLink.title = [clipboard setString:_link forType:NSPasteboardTypeString] ? @"已复制" : @"复制失败";
    [_copyLink performSelector:@selector(setTitle:) withObject:@"复制连接链接" afterDelay:1.5];
}

- (void)enlarge:(id)sender {
    if (!_qr.image) return;
    NSAlert *alert = dialog(@"扫码连接", _addresses.title, @"完成", nil);
    NSImageView *view = [NSImageView imageViewWithImage:_qr.image];
    CGFloat side = MIN(480, _window.screen.visibleFrame.size.height * 0.60);
    view.frame = NSMakeRect(0, 0, side, side);
    view.imageScaling = NSImageScaleProportionallyUpOrDown;
    alert.accessoryView = view;
    [alert runModal];
}

- (void)custom:(id)sender {
    NSAlert *alert = dialog(@"自定义地址", @"填写手机可访问的完整地址。只保存根地址，访问口令随服务更新。",
                            @"保存", @"取消");
    NSTextField *address = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 24)];
    address.stringValue = _customAddress ?: @"";
    address.placeholderString = @"https://remote.example.com:8443/";
    alert.accessoryView = address;
    alert.window.initialFirstResponder = address;
    while ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *error = request(@{@"action": @"custom", @"address": address.stringValue})[@"error"];
        if (!error) { [self poll:nil]; break; }
        alert.informativeText = error;
    }
}

- (void)webChanged:(NSButton *)sender {
    NSButton *open = [sender.superview viewWithTag:1];
    open.enabled = sender.state == NSControlStateValueOn;
    if (!open.enabled) open.state = NSControlStateValueOff;
}

- (void)settings:(id)sender {
    if (!_settings.enabled || NSApp.modalWindow) return;
    NSDictionary *config = request(@{@"action": @"settings"});
    if (config[@"error"]) {
        [dialog(@"无法读取设置", config[@"error"], @"好", nil) runModal];
        return;
    }
    NSAlert *alert = dialog(@"连接设置", @"口令留空时，每次启动生成新口令。只读项由启动参数或环境变量控制。",
                           @"保存并重启服务", @"取消");
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 384, 172)];
    NSDictionary *locked = config[@"locked"];
    NSMutableDictionary<NSString *, NSControl *> *controls = [NSMutableDictionary dictionary];
    NSArray *keys = @[@"host", @"port", @"password", @"web", @"open"];
    NSArray *titles = @[@"监听地址", @"端口", @"固定访问口令", @"网页访问", @"启动时打开网页"];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSString *key = keys[i];
        BOOL readOnly = [locked[key] boolValue];
        NSString *title = readOnly ? [titles[i] stringByAppendingString:@"（只读）"] : titles[i];
        CGFloat y = 140 - i * 34;
        NSControl *control;
        if (i < 3) {
            label(form, NSMakeRect(0, y, 140, 21), title);
            NSTextField *field = i == 2 ? [NSSecureTextField new] : [NSTextField new];
            field.frame = NSMakeRect(142, y, 240, 24);
            field.stringValue = config[key] ?: @"";
            field.accessibilityLabel = title;
            control = field;
        } else {
            NSButton *check = [NSButton checkboxWithTitle:title target:nil action:NULL];
            check.frame = NSMakeRect(142, y, 240, 24);
            check.state = [config[key] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
            control = check;
        }
        control.enabled = !readOnly;
        controls[key] = control;
        [form addSubview:control];
    }
    if (![locked[@"open"] boolValue]) {
        controls[@"open"].tag = 1;
        controls[@"web"].action = @selector(webChanged:);
        controls[@"web"].target = self;
        [self webChanged:(NSButton *)controls[@"web"]];
    }
    alert.accessoryView = form;
    alert.window.initialFirstResponder = controls[@"host"];
    while ([alert runModal] == NSAlertFirstButtonReturn) {
        // Objective-C 中比较表达式的类型是 int，先转为 BOOL 以序列化成 JSON 布尔值。
        BOOL web = controls[@"web"].intValue != 0;
        BOOL open = controls[@"open"].intValue != 0;
        NSDictionary *result = request(@{@"action": @"save", @"host": controls[@"host"].stringValue,
            @"port": controls[@"port"].stringValue, @"password": controls[@"password"].stringValue,
            @"web": @(web), @"open": @(open)});
        if (!result[@"error"]) { [self poll:nil]; break; }
        alert.informativeText = result[@"error"];
        if (result[@"field"]) alert.window.initialFirstResponder = controls[result[@"field"]];
    }
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    [self refreshLogin];
}

- (void)refreshLogin {
    if (!_login) return;
    SMAppServiceStatus status = SMAppService.mainAppService.status;
    BOOL pending = status == SMAppServiceStatusRequiresApproval;
    _login.title = pending ? @"登录时打开（待批准）" : @"登录时打开";
    _login.state = pending || status == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)login:(NSButton *)sender {
    SMAppService *service = SMAppService.mainAppService;
    NSError *error = nil;
    if (sender.state == NSControlStateValueOn) [service registerAndReturnError:&error];
    else [service unregisterAndReturnError:&error];
    [self refreshLogin];
    if (service.status == SMAppServiceStatusRequiresApproval) {
        NSAlert *alert = dialog(@"登录项需要批准", @"请在系统设置中允许 Codex Remote 登录时打开。",
                               @"打开系统设置", @"稍后");
        if ([alert runModal] == NSAlertFirstButtonReturn) [SMAppService openSystemSettingsLoginItems];
    } else if (error) {
        [dialog(@"无法更新登录项", error.localizedDescription, @"好", nil) runModal];
    }
}
@end

void cr_run(bool tray, const uint8_t *icon, size_t length) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        // NSApplication.delegate 是弱引用，控制器必须存活到整个消息循环结束。
        __attribute__((objc_precise_lifetime)) RemoteController *controller = [RemoteController new];
        controller.tray = tray;
        controller.brand = [[NSImage alloc] initWithData:[NSData dataWithBytes:icon length:length]]
            ?: NSApp.applicationIconImage;
        NSApp.delegate = controller;
        [NSApp run];
        NSApp.delegate = nil;
    }
}
