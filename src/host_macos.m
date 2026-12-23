// AppKit 只负责展示和收集输入。连接、口令、二维码与配置校验由 Rust 主机统一处理。
#import <AppKit/AppKit.h>
#import <ServiceManagement/ServiceManagement.h>

extern char *cr_request(const char *json);
extern void cr_free(char *response);
extern void cr_set_recovery_enabled(bool enabled);
extern void cr_set_dot_enabled(bool enabled);
extern void cr_set_dot_send_enabled(bool enabled);

// 本机单独保存三项权限，不随连接配置导入。升级时即使已经允许查看，也不会授权发送。
static NSString *const CRRecoveryKey = @"HostRemoteRecovery";
static NSString *const CRDotEnabledKey = @"HostDotRemoteViewing";
static NSString *const CRDotSendEnabledKey = @"HostDotRemoteSending";
static bool accessPreference(NSString *key) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:key];
    // boolForKey: 会把字符串 "YES" 和非零数字也转成真。缺失或损坏的偏好一律按关闭处理。
    return value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() && [value boolValue];
}

static void saveAccessPreference(NSString *key, bool enabled) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id previous = [defaults objectForKey:key];
    // macOS 可能认为数字 1 和布尔值 YES 相等，从而跳过类型更新。只有用户主动
    // 操作开关时才清除类型错误的旧值，确保下次启动能按严格布尔规则恢复权限。
    if (previous && CFGetTypeID((__bridge CFTypeRef)previous) != CFBooleanGetTypeID()) {
        [defaults removeObjectForKey:key];
    }
    [defaults setBool:enabled forKey:key];
}

// 工作线程可能正在处理请求。撤销时先禁止发送，恢复时先允许查看，
// 确保两个回调之间不会出现“不可查看但可发送”的瞬时状态。
static void applyDotPermissions(bool viewing, bool sending) {
    if (!viewing) cr_set_dot_send_enabled(false);
    cr_set_dot_enabled(viewing);
    if (viewing) cr_set_dot_send_enabled(sending);
}

void cr_restore_host_permissions(void) {
    // Rust 在 AppKit 事件循环和主机工作线程启动前调用，因此单独创建自动释放池。
    @autoreleasepool {
        cr_set_recovery_enabled(accessPreference(CRRecoveryKey));
        bool viewing = accessPreference(CRDotEnabledKey);
        // 清除不匹配的旧授权，防止之后仅开启查看就恢复发送权限。
        if (!viewing) [NSUserDefaults.standardUserDefaults removeObjectForKey:CRDotSendEnabledKey];
        applyDotPermissions(viewing, accessPreference(CRDotSendEnabledKey));
    }
}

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

// 涉及服务重启、停止或退出时，回车和 Esc 默认保留当前工作，避免误操作。
static BOOL approve(NSString *title, NSString *message, NSString *action) {
    NSAlert *alert = dialog(title, message, @"取消", action);
    alert.alertStyle = NSAlertStyleWarning;
    alert.buttons.lastObject.hasDestructiveAction = YES;
    alert.buttons.lastObject.keyEquivalent = @"";
    alert.buttons.firstObject.keyEquivalent = @"\r";
    return [alert runModal] == NSAlertSecondButtonReturn;
}

// 以下图片常量与 Rust cr_artwork 的只读资源表对应，所有窗口共用一份解码结果。
typedef NS_ENUM(uint8_t, CRArtwork) { CRLogo, CRDay, CRNight, CRDayIdle, CRNightIdle };
extern const uint8_t *cr_artwork(uint8_t index, size_t *length);
static NSImage *artwork(CRArtwork index) {
    static NSImage *images[5];
    if (!images[index]) {
        size_t length = 0;
        const uint8_t *bytes = cr_artwork(index, &length);
        images[index] = [[NSImage alloc] initWithData:[NSData dataWithBytes:bytes length:length]];
    }
    return images[index];
}

static BOOL dark(NSAppearance *appearance) {
    return [[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,
        NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
}

static NSColor *rgb(unsigned value) {
    return [NSColor colorWithSRGBRed:(value >> 16) / 255.0
        green:((value >> 8) & 255) / 255.0 blue:(value & 255) / 255.0 alpha:1];
}

// 与 App 共用紫色强调色、近白纸面和深蓝灰背景。由系统按当前有效外观解析颜色，
// 不依赖启动时的主题判断，偏好为“跟随系统”时也能即时刷新。
static NSColor *pair(unsigned light, unsigned night) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        return rgb(dark(appearance) ? night : light);
    }];
}
static NSColor *ink(void) { return pair(0x1a1a28, 0xf5f4fe); }
static NSColor *muted(void) { return pair(0x686a80, 0xb1b2c5); }
static NSColor *accent(void) { return pair(0x6047e7, 0xb3a3ff); }
static NSColor *paper(void) { return pair(0xffffff, 0x1a1a23); }
static NSColor *line(void) { return pair(0xe8e8f1, 0x323342); }
static NSColor *danger(void) { return pair(0xb82d49, 0xff9ea9); }

static NSTextField *label(NSView *parent, NSRect frame, NSString *text,
                          CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *field = [NSTextField wrappingLabelWithString:text];
    field.frame = frame;
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.textColor = color;
    [parent addSubview:field];
    return field;
}

static NSImage *symbol(NSString *name, NSColor *color) {
    // 系统的 eye.slash 表示划掉的眼睛。扫码区沿用原型的闭眼轮廓，避免依赖特定系统版本的符号。
    if ([name isEqual:@"closed-eye"]) {
        return [NSImage imageWithSize:NSMakeSize(20, 20) flipped:YES drawingHandler:^BOOL(NSRect __unused rect) {
            NSBezierPath *eye = [NSBezierPath bezierPath];
            [eye moveToPoint:NSMakePoint(1.5, 7)];
            [eye curveToPoint:NSMakePoint(18.5, 7) controlPoint1:NSMakePoint(5.5, 13)
                       controlPoint2:NSMakePoint(14.5, 13)];
            for (CGFloat sign = -1; sign <= 1; sign += 2) {
                [eye moveToPoint:NSMakePoint(10 + sign * 6.4, 9.3)];
                [eye lineToPoint:NSMakePoint(10 + sign * 8.2, 11.6)];
                [eye moveToPoint:NSMakePoint(10 + sign * 2.3, 11.3)];
                [eye lineToPoint:NSMakePoint(10 + sign * 3, 14.2)];
            }
            eye.lineWidth = 1.6;
            eye.lineCapStyle = NSLineCapStyleRound;
            [color setStroke];
            [eye stroke];
            return YES;
        }];
    }
    NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    return [image imageWithSymbolConfiguration:
        [NSImageSymbolConfiguration configurationWithHierarchicalColor:color]];
}

// 系统符号并非都呈正方形。按图标中心等比绘制，避免眼睛和箭头被纵向拉长。
static void drawSymbol(NSImage *icon, CGFloat x, CGFloat y, CGFloat side) {
    NSSize size = icon.size;
    CGFloat longest = MAX(size.width, size.height);
    if (longest <= 0) return;
    CGFloat width = size.width * side / longest, height = size.height * side / longest;
    [icon drawInRect:NSMakeRect(round(x - width / 2), round(y - height / 2), width, height)];
}

// 顶部使用原生红黄绿按钮。窗口内容采用左上角原点，侧边插画等比缩放并固定地平线，
// 全屏和窄窗口都不裁掉接收天线。静止图不带信号波纹，用于配置页或服务已停止时。
@interface CRSurface : NSView
@property BOOL landscape, sidebar, transmitting;
@property (strong) NSColor *fill;
@property CGFloat radius;
@end

@implementation CRSurface
- (BOOL)isFlipped { return YES; }
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    if (_fill) {
        [_fill setFill];
        [[NSBezierPath bezierPathWithRoundedRect:b xRadius:_radius yRadius:_radius] fill];
    }
    if (!_landscape) return;
    BOOL night = dark(self.effectiveAppearance);
    NSColor *sky = _sidebar ? pair(0xeeefff, 0x282842) : pair(0xe3e8ff, 0x191934);
    [sky setFill];
    NSRectFill(b);
    NSImage *scene = artwork(_transmitting ? (night ? CRNight : CRDay) :
                                            (night ? CRNightIdle : CRDayIdle));
    CGFloat height = NSWidth(b) * 1.5;
    NSRect area = NSMakeRect(0, NSHeight(b) - height, NSWidth(b), height);
    [scene drawInRect:area fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
             fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
    if (_sidebar || NSMinY(area) > 1) {
        NSGradient *fade = [[NSGradient alloc] initWithStartingColor:sky
            endingColor:[sky colorWithAlphaComponent:0]];
        // 端点只限定渐变的纵向范围，水平方向会铺满当前绘图上下文。AppKit 不一定
        // 为子视图裁剪，需把侧栏和高窗口下首页的过渡色都限制在各自的插画内。
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(area);
        [fade drawFromPoint:area.origin toPoint:NSMakePoint(0, NSMinY(area) + height * 0.37) options:0];
        [NSGraphicsContext restoreGraphicsState];
    }
}
@end

static CRSurface *surface(NSView *parent, NSRect frame, NSColor *fill, CGFloat radius) {
    CRSurface *view = [[CRSurface alloc] initWithFrame:frame];
    view.fill = fill;
    view.radius = radius;
    [parent addSubview:view];
    return view;
}

// 不自行处理鼠标与键盘事件，保留 NSButton 的焦点、辅助功能、按下和禁用语义。
// 为二维码单独留完整白色静区，四角线只画在外缘；所有二维码显示都关闭插值。
typedef NS_ENUM(NSInteger, CRStyle) {
    CRText, CRGlass, CRPrimary, CRSecondary, CRSelected, CRLink, CRDanger, CRAddress, CRCode,
    CRNavigation, CRCurrentPage
};
@interface CRButton : NSButton
@property CRStyle style;
@property (copy) NSString *glyph;
@end
@implementation CRButton
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    CGFloat w = NSWidth(b), h = NSHeight(b);
    BOOL night = dark(self.effectiveAppearance);
    BOOL selected = _style == CRCurrentPage;
    BOOL navigation = _style == CRNavigation || selected;
    NSColor *fg = ink(), *bg = nil, *border = nil;
    switch (_style) {
        case CRPrimary:
            // 不可用时保留清晰的文字，不把半透明白字叠在浅紫色背景上。
            bg = self.enabled ? pair(0x6651ef, 0x715af3) : pair(0xededf5, 0x30303f);
            fg = self.enabled ? NSColor.whiteColor : muted();
            break;
        case CRNavigation: case CRCurrentPage:
            bg = selected ? pair(0xffffff, 0x443c70) : nil;
            fg = selected ? pair(0x5540cf, 0xd5cdff) : pair(0x53556e, 0xc4c5dc);
            break;
        case CRSecondary: case CRAddress:
            bg = paper();
            border = pair(0xdcddea, 0x434356);
            break;
        case CRGlass:
            bg = [NSColor.whiteColor colorWithAlphaComponent:night ? 0.11 : 0.70];
            fg = pair(0x383754, 0xe5e6ff);
            break;
        case CRSelected: bg = pair(0xf0edff, 0x342e55); fg = accent(); break;
        case CRLink: fg = accent(); break;
        case CRDanger: fg = danger(); break;
        case CRText: fg = muted(); break;
        case CRCode:
            // 遮罩本身也可点击。是否绘制码点仅取决于按钮当前是否持有图片。
            bg = self.image ? NSColor.whiteColor : pair(0xf5f4fd, 0x27253a);
            border = self.image ? rgb(0xe5e5f0) : pair(0xe5e5f0, 0x434356);
            break;
    }
    CGFloat radius = _style == CRCode ? 16 : 11;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                         xRadius:radius yRadius:radius];
    if (bg) {
        // 二维码区域始终使用不透明底色，避免重新隐藏时透出先前的码点。
        [(self.enabled || _style == CRPrimary || _style == CRCode ? bg : [bg colorWithAlphaComponent:0.5]) setFill];
        [shape fill];
    }
    // 左边的短线让当前页在弱色差和灰度显示下仍然易于辨认。
    if (selected) {
        [accent() setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1, (h - 20) / 2, 3, 20)
                                         xRadius:1.5 yRadius:1.5] fill];
    }
    if (border) { [border setStroke]; [shape stroke]; }
    if (_style == CRCode) {
        if (self.image) {
            [self.image drawInRect:NSInsetRect(b, 4, 4) fromRect:NSZeroRect
                operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
                hints:@{NSImageHintInterpolation:@(NSImageInterpolationNone)}];
        } else {
            // 遮罩直接替代码点，复用外框和四角。按钮自身不再持有可被放大的图片。
            drawSymbol(symbol(@"lock", accent()), w / 2, h / 2 - 16, 28);
            NSDictionary *attrs = @{NSFontAttributeName:self.font, NSForegroundColorAttributeName:muted()};
            NSString *message = @"点击显示二维码";
            CGFloat width = [message sizeWithAttributes:attrs].width;
            [message drawAtPoint:NSMakePoint(round((w - width) / 2), h / 2 + 10) withAttributes:attrs];
        }
        [NSGraphicsContext saveGraphicsState];
        NSBezierPath *clip = [NSBezierPath bezierPath];
        for (int i = 0; i < 4; i++) {
            CGFloat x = i & 1 ? w - 25 : 0;
            CGFloat y = i & 2 ? h - 25 : 0;
            [clip appendBezierPathWithRect:NSMakeRect(x, y, 25, 25)];
        }
        [clip addClip];
        [rgb(0x7963f5) setStroke];
        shape.lineWidth = 4;
        [shape stroke];
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    if (self.highlighted) {
        [[accent() colorWithAlphaComponent:0.16] setFill];
        [shape fill];
    }
    if (!self.enabled && _style != CRPrimary) fg = [fg colorWithAlphaComponent:0.54];
    NSFont *font = self.font;
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:fg,
                            NSParagraphStyleAttributeName:style};
    NSSize text = [self.title sizeWithAttributes:attrs];
    CGFloat gap = _glyph ? (self.title.length ? 24 : 16) : 0;
    CGFloat x = _style == CRAddress ? 16 : MAX(6, floor((w - text.width - gap) / 2));
    if (navigation) { x = 15; gap = 30; }
    if (_glyph)
        drawSymbol(symbol(_glyph, fg), x + 8, h / 2, navigation || !self.title.length ? 19 : 16);
    if (_style == CRAddress)
        drawSymbol(symbol(@"chevron.down", muted()), w - 24, h / 2, 12);
    x += gap;
    [self.title drawInRect:NSMakeRect(x, floor((h - text.height) / 2),
        MAX(0, w - x - (_style == CRAddress ? 38 : 2)), ceil(text.height) + 1) withAttributes:attrs];
}
@end

static NSImage *brandIcon(CGFloat size) {
    NSImage *icon = [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO
        drawingHandler:^BOOL(NSRect rect) {
            CGFloat radius = size * 0.22;
            [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] addClip];
            [artwork(CRLogo) drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                      fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
            return YES;
        }];
    icon.template = NO;
    icon.accessibilityDescription = @"Codex Remote";
    return icon;
}

static void addBrand(NSView *parent, CGFloat x, CGFloat y) {
    NSImageView *icon = [NSImageView imageViewWithImage:brandIcon(28)];
    icon.frame = NSMakeRect(x, y, 28, 28);
    [parent addSubview:icon];
    label(parent, NSMakeRect(x + 37, y + 2, 159, 26), @"Codex Remote", 17, NSFontWeightSemibold, ink());
}

typedef NS_ENUM(NSInteger, CRPage) { CRConnection, CRPreferences, CRConfiguration, CRAttachments };

@interface RemoteController : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate> {
    NSWindow *_window;
    NSStatusItem *_item;
    NSMenuItem *_menuStatus, *_menuToggle;
    CRSurface *_poster, *_sidebar, *_join, *_empty, *_prefs, *_form, *_dot;
    CRButton *_service, *_settings, *_qr, *_qrEye, *_zoom, *_copyLink, *_addresses, *_update, *_notice;
    CRButton *_action, *_details, *_preferencesNav, *_configNav, *_save, *_reveal;
    CRSurface *_attachments;
    CRButton *_attachmentsNav, *_refreshUploads, *_openUploads, *_clearUploads;
    NSTextField *_uploadSummary, *_uploadMessage;
    NSSegmentedControl *_retention;
    NSDictionary *_uploadState;
    NSSwitch *_login, *_dotAccess, *_dotSendAccess;
    NSSegmentedControl *_theme;
    NSProgressIndicator *_spinner;
    NSTextField *_status, *_hint, *_heading, *_instruction, *_emptyTitle, *_detail, *_loginInfo;
    NSTextField *_host, *_port, *_password, *_visiblePassword, *_effect, *_formError;
    NSTextField *_networkHelp, *_passwordHelp, *_invalidInput;
    NSDictionary *_state, *_configuration;
    NSString *_link;
    CRPage _page;
    BOOL _quitting, _qrMasked;
}
@property BOOL tray;
@property (copy) NSString *version;
@end

@implementation RemoteController

- (void)buildMenus {
    NSMenu *main = [NSMenu new];
    NSMenu *app = [[NSMenu alloc] initWithTitle:@"Codex Remote"];
    [main addItemWithTitle:app.title action:NULL keyEquivalent:@""].submenu = app;
    [app addItemWithTitle:@"偏好设置…" action:@selector(settings:) keyEquivalent:@","].target = self;
    [app addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"退出 Codex Remote" action:@selector(exit:) keyEquivalent:@"q"].target = self;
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
    _item.button.image = brandIcon(18);
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    _menuStatus = [menu addItemWithTitle:@"Codex Remote" action:NULL keyEquivalent:@""];
    _menuStatus.enabled = NO;
    [menu addItemWithTitle:@"显示连接窗口" action:@selector(show:) keyEquivalent:@""].target = self;
    _menuToggle = [menu addItemWithTitle:@"启动服务" action:@selector(toggle:) keyEquivalent:@""];
    _menuToggle.target = self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出 Codex Remote" action:@selector(exit:) keyEquivalent:@"q"].target = self;
    _item.menu = menu;
}

- (CRButton *)add:(NSView *)parent title:(NSString *)title icon:(NSString *)icon
            style:(CRStyle)style action:(SEL)action frame:(NSRect)frame {
    CRButton *button = [[CRButton alloc] initWithFrame:frame];
    button.bordered = NO;
    button.title = title;
    button.glyph = icon;
    button.style = style;
    button.target = self;
    button.action = action;
    button.font = [NSFont systemFontOfSize:style == CRPrimary || style == CRAddress ? 15 : 14
                                 weight:NSFontWeightMedium];
    [parent addSubview:button];
    return button;
}

- (void)buildConnection:(NSView *)root {
    _poster = surface(root, NSZeroRect, nil, 0);
    _poster.landscape = YES;
    addBrand(_poster, 96, 24);
    _dot = surface(_poster, NSMakeRect(40, 109, 13, 13), accent(), 7);
    _status = label(_poster, NSMakeRect(65, 93, 280, 50), @"正在准备连接", 32, NSFontWeightBold, ink());
    NSImageView *machine = [NSImageView imageViewWithImage:symbol(@"laptopcomputer", muted())];
    machine.frame = NSMakeRect(38, 155, 18, 18);
    [_poster addSubview:machine];
    NSTextField *hostName = label(_poster, NSMakeRect(64, 153, 260, 24),
        NSProcessInfo.processInfo.hostName, 15, NSFontWeightMedium, pair(0x52546d, 0xe5e6ff));
    hostName.lineBreakMode = NSLineBreakByTruncatingTail;
    hostName.maximumNumberOfLines = 1;
    hostName.toolTip = hostName.stringValue;
    [self add:_poster title:@"收起到菜单栏" icon:@"menubar.arrow.up.rectangle" style:CRGlass
         action:@selector(hide:) frame:NSMakeRect(36, 199, 142, 37)];
    _service = [self add:_poster title:@"停止服务" icon:@"stop" style:CRGlass
        action:@selector(service:) frame:NSMakeRect(188, 199, 116, 37)];
    // 提示独占左栏一行，不挤占右栏的二维码或桥接更新入口。
    _notice = [self add:_poster title:@"查看桌面提示" icon:@"exclamationmark.triangle"
        style:CRGlass action:@selector(loginNotice:) frame:NSMakeRect(36, 248, 268, 37)];
    _notice.hidden = YES;
    _settings = [self add:root title:@"设置" icon:@"gearshape" style:CRText
        action:@selector(settings:) frame:NSZeroRect];
    _settings.accessibilityLabel = @"偏好设置";

    _join = surface(root, NSZeroRect, nil, 0);
    _update = [self add:_join title:@"连接组件可更新，当前连接仍可用" icon:@"arrow.triangle.2.circlepath"
        style:CRSelected action:@selector(repair:) frame:NSMakeRect(8, 34, 344, 33)];
    _heading = label(_join, NSZeroRect, @"连接手机", 26, NSFontWeightBold, ink());
    _heading.alignment = NSTextAlignmentCenter;
    _instruction = label(_join, NSZeroRect, @"打开手机 App，点击「扫码连接」",
        14, NSFontWeightRegular, muted());
    _instruction.alignment = NSTextAlignmentCenter;
    // 仅新建窗口时默认隐藏。地址和服务状态会反复刷新，不能在刷新时重置用户的选择。
    _qrMasked = YES;
    _qr = [self add:_join title:@"" icon:nil style:CRCode action:@selector(toggleQr:) frame:NSZeroRect];
    _qr.imagePosition = NSImageOnly;
    _qrEye = [self add:_join title:@"" icon:@"closed-eye" style:CRSelected
        action:@selector(toggleQr:) frame:NSZeroRect];
    _zoom = [self add:_join title:@"" icon:@"arrow.up.right.and.arrow.down.left" style:CRText
        action:@selector(enlarge:) frame:NSZeroRect];
    _zoom.accessibilityLabel = @"放大连接二维码";
    _addresses = [self add:_join title:@"" icon:@"wifi" style:CRAddress
        action:@selector(pickAddress:) frame:NSMakeRect(8, 382, 344, 46)];
    _copyLink = [self add:_join title:@"复制连接链接" icon:@"doc.on.doc" style:CRPrimary
        action:@selector(copyLink:) frame:NSMakeRect(8, 441, 344, 46)];
    _hint = label(_join, NSMakeRect(0, 507, 360, 34), @"", 13, NSFontWeightRegular, muted());
    _hint.alignment = NSTextAlignmentCenter;

    _empty = surface(root, NSZeroRect, nil, 0);
    _spinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(164, 70, 32, 32)];
    _spinner.style = NSProgressIndicatorStyleSpinning;
    _spinner.displayedWhenStopped = NO;
    [_empty addSubview:_spinner];
    _emptyTitle = label(_empty, NSMakeRect(0, 127, 360, 40), @"", 26, NSFontWeightBold, ink());
    _detail = label(_empty, NSMakeRect(7, 185, 346, 77), @"", 15, NSFontWeightRegular, muted());
    _emptyTitle.alignment = _detail.alignment = NSTextAlignmentCenter;
    _action = [self add:_empty title:@"" icon:nil style:CRPrimary action:@selector(primary:)
        frame:NSMakeRect(83, 266, 194, 46)];
    _details = [self add:_empty title:@"查看问题详情" icon:@"info.circle" style:CRLink
        action:@selector(details:) frame:NSMakeRect(80, 325, 200, 36)];
}

- (void)buildPreferences:(NSView *)root {
    _sidebar = surface(root, NSZeroRect, nil, 0);
    _sidebar.landscape = _sidebar.sidebar = YES;
    addBrand(_sidebar, 24, 62);
    // 返回、偏好和配置共享图标与文字的起点，整行都是按钮的点击区域。
    [self add:_sidebar title:@"返回连接" icon:@"arrow.left" style:CRNavigation
         action:@selector(back:) frame:NSMakeRect(16, 104, 214, 40)];
    surface(_sidebar, NSMakeRect(24, 154, 198, 1), pair(0xdadaf0, 0x41415e), 0);
    _preferencesNav = [self add:_sidebar title:@"偏好设置" icon:@"slider.horizontal.3" style:CRNavigation
        action:@selector(settings:) frame:NSMakeRect(16, 168, 214, 44)];
    _configNav = [self add:_sidebar title:@"连接配置" icon:@"network" style:CRNavigation
        action:@selector(config:) frame:NSMakeRect(16, 218, 214, 44)];
    _attachmentsNav = [self add:_sidebar title:@"附件管理" icon:@"paperclip" style:CRNavigation
        action:@selector(attachments:) frame:NSMakeRect(16, 268, 214, 44)];
    _prefs = surface(root, NSZeroRect, nil, 0);
    label(_prefs, NSMakeRect(0, 18, 588, 40), @"偏好设置", 26, NSFontWeightBold, ink());
    label(_prefs, NSMakeRect(0, 60, 260, 22), @"通用", 14, NSFontWeightMedium, muted());
    label(_prefs, NSMakeRect(0, 412, 260, 22), @"关于", 14, NSFontWeightMedium, muted());
    NSString *dotTitle = @"允许远程查看 Dot";
    NSString *dotInfo = @"能登录本主机的所有客户端均可查看当前 Codex 账号的 Dot 消息。\n打开对话可能将消息标为已读。";
    NSString *sendTitle = @"允许远程发送 Dot 消息";
    NSString *sendInfo = @"能登录本主机的所有设备都可代表你向 Dot 发送消息。";
    NSString *repairTitle = @"允许远程修复 Codex";
    NSString *repairInfo = @"故障时所有已登录客户端均可启动或重启桌面应用，可能中断任务。";
    NSArray *names = @[@"外观", @"登录时打开", @"关闭窗口时", dotTitle, sendTitle, repairTitle, @"Codex Remote"];
    NSArray *icons = @[@"sun.max", @"power", @"menubar.rectangle", @"bubble.left.and.bubble.right",
                       @"paperplane", @"wrench.and.screwdriver", @"info.circle"];
    NSArray *descriptions = @[@"", @"登录系统后自动启动并收起到菜单栏", @"收起到菜单栏，保持手机连接",
        dotInfo, sendInfo, repairInfo, [NSString stringWithFormat:@"版本 %@ · macOS", self.version]];
    // 偏好页高度固定。常规行用相同的间距，Dot 额外留一行完整显示已读提示。
    const CGFloat top = 81, step = 52, extra = 18;
    const NSUInteger dotRow = 3;
    const CGFloat dotTop = top + dotRow * step, sendTop = dotTop + step + extra;
    for (NSUInteger i = 0; i < names.count; i++) {
        CGFloat y = i == names.count - 1 ? 438 : top + i * step + (i > dotRow ? extra : 0);
        CRSurface *tile = surface(_prefs, NSMakeRect(0, y + 4, 38, 38), pair(0xf0edff, 0x342e55), 10);
        NSImageView *icon = [NSImageView imageViewWithImage:symbol(icons[i], accent())];
        icon.frame = NSMakeRect(9, 9, 20, 20);
        [tile addSubview:icon];
        label(_prefs, NSMakeRect(52, i ? y : y + 12, 276, 23), names[i], 15, NSFontWeightSemibold, ink());
        NSTextField *detail = label(_prefs, NSMakeRect(52, y + 22, 448, i == dotRow ? 40 : 22), descriptions[i],
                                      13, NSFontWeightRegular, muted());
        if (i == 1) _loginInfo = detail;
        surface(_prefs, NSMakeRect(0, NSMaxY(detail.frame) + 6, 588, 1), line(), 0);
    }
    _theme = [NSSegmentedControl segmentedControlWithLabels:@[@"跟随系统", @"浅色", @"深色"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(themeChanged:)];
    _theme.frame = NSMakeRect(372, top + 6, 216, 34);
    _theme.accessibilityLabel = @"外观";
    NSInteger mode = [NSUserDefaults.standardUserDefaults integerForKey:@"HostAppearance"];
    _theme.selectedSegment = mode >= 0 && mode < _theme.segmentCount ? mode : 0;
    [self themeChanged:nil];
    [_prefs addSubview:_theme];
    _login = [[NSSwitch alloc] initWithFrame:NSMakeRect(538, top + step + 8, 46, 30)];
    _login.target = self;
    _login.action = @selector(login:);
    _login.accessibilityLabel = @"登录时打开";
    [_prefs addSubview:_login];
    [self refreshLogin];
    _dotAccess = [[NSSwitch alloc] initWithFrame:NSMakeRect(538, dotTop + 8, 46, 30)];
    _dotAccess.state = accessPreference(CRDotEnabledKey) ? NSControlStateValueOn : NSControlStateValueOff;
    _dotAccess.target = self;
    _dotAccess.action = @selector(dotAccessChanged:);
    _dotAccess.accessibilityLabel = dotTitle;
    _dotAccess.accessibilityHelp = dotInfo;
    [_prefs addSubview:_dotAccess];
    _dotSendAccess = [[NSSwitch alloc] initWithFrame:NSMakeRect(538, sendTop + 8, 46, 30)];
    _dotSendAccess.enabled = _dotAccess.state == NSControlStateValueOn;
    _dotSendAccess.state = _dotSendAccess.enabled && accessPreference(CRDotSendEnabledKey)
        ? NSControlStateValueOn : NSControlStateValueOff;
    _dotSendAccess.target = self;
    _dotSendAccess.action = @selector(dotAccessChanged:);
    _dotSendAccess.accessibilityLabel = sendTitle;
    _dotSendAccess.accessibilityHelp = sendInfo;
    [_prefs addSubview:_dotSendAccess];
    NSSwitch *repair = [[NSSwitch alloc] initWithFrame:NSMakeRect(538, sendTop + step + 8, 46, 30)];
    repair.state = accessPreference(CRRecoveryKey) ? NSControlStateValueOn : NSControlStateValueOff;
    repair.target = self;
    repair.action = @selector(recoveryChanged:);
    repair.accessibilityLabel = repairTitle;
    repair.accessibilityHelp = repairInfo;
    [_prefs addSubview:repair];
    label(_prefs, NSMakeRect(0, 521, 394, 22), @"退出后，电脑上的任务会继续运行。",
          13, NSFontWeightRegular, muted());
    [self add:_prefs title:@"退出程序" icon:@"power" style:CRDanger action:@selector(exit:)
         frame:NSMakeRect(466, 510, 122, 42)];
}

- (void)buildAttachments:(NSView *)root {
    _attachments = surface(root, NSZeroRect, nil, 0);
    label(_attachments, NSMakeRect(0, 30, 588, 40), @"附件管理", 26, NSFontWeightBold, ink());
    label(_attachments, NSMakeRect(0, 84, 588, 24), @"手机等客户端上传到本机的图片和文件",
          14, NSFontWeightRegular, muted());
    CRSurface *usage = surface(_attachments, NSMakeRect(0, 124, 588, 88), pair(0xf5f4fe, 0x29283e), 14);
    label(usage, NSMakeRect(20, 14, 250, 22), @"本机占用", 13, NSFontWeightMedium, muted());
    _uploadSummary = label(usage, NSMakeRect(20, 40, 306, 32), @"正在统计…", 19, NSFontWeightSemibold, ink());
    _refreshUploads = [self add:usage title:@"刷新" icon:@"arrow.clockwise" style:CRLink
        action:@selector(refreshUploads:) frame:NSMakeRect(338, 24, 86, 40)];
    _openUploads = [self add:usage title:@"打开文件夹" icon:@"folder" style:CRSecondary
        action:@selector(openUploads:) frame:NSMakeRect(432, 24, 138, 40)];

    label(_attachments, NSMakeRect(0, 248, 190, 26), @"保留期限", 16, NSFontWeightSemibold, ink());
    _retention = [NSSegmentedControl segmentedControlWithLabels:@[@"永久保留", @"7 天", @"30 天", @"90 天"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(retentionChanged:)];
    _retention.frame = NSMakeRect(254, 242, 334, 36);
    _retention.accessibilityLabel = @"附件保留期限";
    [_attachments addSubview:_retention];
    label(_attachments, NSMakeRect(0, 292, 588, 50),
          @"默认永久保留，期限从上传时算起。确认后立即清理到期附件，之后每次启动服务时和运行期间每 24 小时检查一次。",
          14, NSFontWeightRegular, muted());
    surface(_attachments, NSMakeRect(0, 355, 588, 1), line(), 0);
    label(_attachments, NSMakeRect(0, 384, 280, 26), @"手动清理", 16, NSFontWeightSemibold, ink());
    _clearUploads = [self add:_attachments title:@"清理附件" icon:@"trash" style:CRDanger
        action:@selector(clearUploads:) frame:NSMakeRect(462, 375, 126, 42)];
    label(_attachments, NSMakeRect(0, 425, 588, 54),
          @"手动清理也会删除未到期的附件。清理时会跳过使用中或状态不明的会话。历史消息会保留，已删除的附件无法恢复。",
          14, NSFontWeightRegular, muted());
    _uploadMessage = label(_attachments, NSMakeRect(0, 492, 588, 66), @"", 14, NSFontWeightMedium, accent());
}

// 所有输入都只写入当前草稿。隐藏口令时只保留安全控件，不在普通文本框留下副本。
- (NSTextField *)input:(NSString *)title frame:(NSRect)frame secure:(BOOL)secure {
    NSTextField *field = secure ? [NSSecureTextField new] : [NSTextField new];
    field.bezelStyle = NSTextFieldRoundedBezel;
    field.controlSize = NSControlSizeLarge;
    field.font = [NSFont systemFontOfSize:16];
    // 原生编辑器按字体和控件规格决定基线。拉高边框不会让文字或光标居中，
    // 因此只给定行宽，在预留行内按系统高度摆放，保留原生选区和键盘焦点环。
    CGFloat height = ceil(field.intrinsicContentSize.height);
    field.frame = NSMakeRect(NSMinX(frame), floor(NSMidY(frame) - height / 2), NSWidth(frame), height);
    field.accessibilityLabel = title;
    field.delegate = self;
    [_form addSubview:field];
    return field;
}

- (void)buildForm:(NSView *)root {
    _form = surface(root, NSZeroRect, nil, 0);
    label(_form, NSMakeRect(0, 30, 588, 40), @"连接配置", 26, NSFontWeightBold, ink());
    label(_form, NSMakeRect(0, 76, 588, 24), @"更改这台电脑监听的地址、端口和访问口令。",
        14, NSFontWeightRegular, muted());
    label(_form, NSMakeRect(0, 124, 340, 24), @"监听地址", 14, NSFontWeightSemibold, ink());
    label(_form, NSMakeRect(450, 124, 138, 24), @"端口", 14, NSFontWeightSemibold, ink());
    _host = [self input:@"监听地址" frame:NSMakeRect(0, 147, 434, 39) secure:NO];
    _port = [self input:@"端口" frame:NSMakeRect(450, 147, 138, 39) secure:NO];
    _networkHelp = label(_form, NSMakeRect(0, 190, 588, 38), @"", 13, NSFontWeightRegular, muted());
    label(_form, NSMakeRect(0, 244, 588, 24), @"固定访问口令（可选）", 14, NSFontWeightSemibold, ink());
    NSRect secret = NSMakeRect(0, 267, 536, 39);
    _password = [self input:@"固定访问口令" frame:secret secure:YES];
    _visiblePassword = [self input:@"固定访问口令" frame:secret secure:NO];
    _visiblePassword.placeholderString = _password.placeholderString = @"留空则每次启动自动生成";
    _visiblePassword.hidden = YES;
    _reveal = [self add:_form title:@"" icon:@"eye" style:CRSelected action:@selector(reveal:)
        frame:NSMakeRect(547, NSMinY(_password.frame) - 2, 41, NSHeight(_password.frame) + 4)];
    _reveal.toolTip = _reveal.accessibilityLabel = @"显示口令";
    _passwordHelp = label(_form, NSMakeRect(0, 310, 588, 24), @"", 13, NSFontWeightRegular, muted());
    _formError = label(_form, NSMakeRect(0, 338, 588, 38), @"", 13, NSFontWeightMedium, danger());
    CRSurface *box = surface(_form, NSMakeRect(0, 382, 588, 72), pair(0xf5f4fc, 0x262636), 12);
    NSImageView *info = [NSImageView imageViewWithImage:symbol(@"info.circle", accent())];
    info.frame = NSMakeRect(16, 26, 20, 20);
    [box addSubview:info];
    _effect = label(box, NSMakeRect(46, 0, 524, 50), @"", 14, NSFontWeightRegular, muted());
    surface(_form, NSMakeRect(0, 490, 588, 1), line(), 0);
    [self add:_form title:@"重新加载" icon:@"arrow.counterclockwise" style:CRText action:@selector(reload:)
         frame:NSMakeRect(0, 510, 126, 42)];
    [self add:_form title:@"取消" icon:nil style:CRSecondary action:@selector(back:)
         frame:NSMakeRect(331, 510, 76, 42)];
    _save = [self add:_form title:@"保存并重启服务" icon:@"arrow.triangle.2.circlepath"
        style:CRPrimary action:@selector(save:) frame:NSMakeRect(420, 510, 168, 42)];
}

- (void)buildWindow {
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
        NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 940, 624)
        styleMask:style backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"Codex Remote";
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.movableByWindowBackground = YES;
    _window.contentMinSize = NSMakeSize(880, 580);
    _window.releasedWhenClosed = NO;
    CRSurface *root = [[CRSurface alloc] initWithFrame:_window.contentView.bounds];
    root.fill = paper();
    _window.contentView = root;
    [self buildConnection:root];
    [self buildPreferences:root];
    [self buildAttachments:root];
    [self buildForm:root];
    _window.delegate = self;
    [_window center];
    [self layoutPages];
}

- (void)windowDidResize:(NSNotification *)notification {
    [self layoutPages];
}

- (void)layoutPages {
    NSRect b = _window.contentView.bounds;
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat width = floor(MIN(w * 0.47, h * 2 / 3));
    CGFloat center = floor((w + width) / 2);
    _poster.frame = NSMakeRect(0, 0, width, h);
    _join.frame = NSMakeRect(center - 180, floor((h - 550) / 2) + 10, 360, 550);
    _empty.frame = NSMakeRect(center - 180, floor((h - 420) / 2), 360, 420);
    _settings.frame = NSMakeRect(w - 104, 22, 88, 34);
    _sidebar.frame = NSMakeRect(0, 0, 246, h);
    _attachments.frame = _prefs.frame = _form.frame = NSMakeRect(floor((w + 246 - 588) / 2), floor((h - 560) / 2), 588, 560);
}

- (void)themeChanged:(NSSegmentedControl *)sender {
    NSInteger mode = _theme.selectedSegment;
    if (sender) [NSUserDefaults.standardUserDefaults setInteger:mode forKey:@"HostAppearance"];
    NSApp.appearance = mode == 1 ? [NSAppearance appearanceNamed:NSAppearanceNameAqua] :
        mode == 2 ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] : nil;
}

- (void)recoveryChanged:(NSSwitch *)sender {
    bool enabled = sender.state == NSControlStateValueOn;
    saveAccessPreference(CRRecoveryKey, enabled);
    cr_set_recovery_enabled(enabled);
}

- (void)dotAccessChanged:(NSSwitch *)sender {
    // 仅主动操作已启用的发送开关才能授予发送权限。再次打开查看时始终从只读开始。
    bool viewing = _dotAccess.state == NSControlStateValueOn;
    bool sending = viewing && sender == _dotSendAccess && _dotSendAccess.enabled &&
                   _dotSendAccess.state == NSControlStateValueOn;
    applyDotPermissions(viewing, sending);
    _dotSendAccess.enabled = viewing;
    _dotSendAccess.state = sending ? NSControlStateValueOn : NSControlStateValueOff;
    // 先写发送状态，避免在两次写入间中断时重新打开查看会复用旧的发送授权。
    saveAccessPreference(CRDotSendEnabledKey, sending);
    saveAccessPreference(CRDotEnabledKey, viewing);
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self buildMenus];
    [self buildWindow];
    // Rust 已根据用户目录中的迁移结果决定是否启动服务，窗口只能消费初始状态。
    [self poll:nil];
    NSAppleEventDescriptor *event = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    BOOL background = _tray || [event paramDescriptorForKeyword:keyAEPropData].enumCodeValue == keyAELaunchedAsLogInItem;
    if (!background || [_state[@"initial"] boolValue] || [_state[@"phase"] isEqual:@"stopped"])
        [self show:nil];
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.2 target:self
                       selector:@selector(poll:) userInfo:nil repeats:YES];
    timer.tolerance = 0.05;
}

- (void)show:(id)sender {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSRunningApplication.currentApplication activateWithOptions:NSApplicationActivateAllWindows];
    if (_window.miniaturized) [_window deminiaturize:nil];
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

// 连接状态与正在编辑的页面彼此独立，后台停止服务时立即销毁旧链接和二维码，
// 同时不覆盖用户尚未保存的设置。再次显示原窗口时保留原来的编辑位置。
- (void)showPage:(CRPage)page {
    if (page != CRConfiguration && _page == CRConfiguration) {
        [self conceal];
        _password.stringValue = @"";
        _configuration = nil;
    }
    _page = page;
    BOOL home = page == CRConnection;
    BOOL available = [_state[@"phase"] isEqual:@"ready"];
    _settings.hidden = _poster.hidden = !home;
    _join.hidden = !home || !available;
    _empty.hidden = !home || available;
    _sidebar.hidden = home;
    _prefs.hidden = page != CRPreferences;
    _form.hidden = page != CRConfiguration;
    _attachments.hidden = page != CRAttachments;
    // NSButton 的 state 会随重复点击翻转。导航高亮只跟随真正打开的页面，
    // 包括再次点击当前页、取消放弃草稿和加载设置失败的情况。
    _configNav.style = page == CRConfiguration ? CRCurrentPage : CRNavigation;
    _preferencesNav.style = page == CRPreferences ? CRCurrentPage : CRNavigation;
    _configNav.accessibilitySelected = page == CRConfiguration;
    _preferencesNav.accessibilitySelected = page == CRPreferences;
    _attachmentsNav.style = page == CRAttachments ? CRCurrentPage : CRNavigation;
    _attachmentsNav.accessibilitySelected = page == CRAttachments;
    _attachmentsNav.needsDisplay = _configNav.needsDisplay = _preferencesNav.needsDisplay = YES;
    [_window recalculateKeyViewLoop];
}

- (void)toggle:(id)sender {
    if ([_state[@"phase"] isEqual:@"ready"]) {
        [self show:nil];
        if (approve(@"停止服务？", @"手机将断开连接，电脑上的任务会继续运行。", @"停止服务"))
            [self send:@{@"action":@"stop"}];
    } else if ([_state[@"initial"] boolValue]) {
        [self show:nil];
        [self config:sender];
    } else if ([_state[@"phase"] isEqual:@"confirm"]) {
        [self show:nil];
        if ([self canLeave]) [self showPage:CRConnection];
    } else {
        [self send:@{@"action":@"start"}];
    }
}

- (void)service:(id)sender {
    NSString *phase = _state[@"phase"];
    if ([phase isEqual:@"ready"]) [self toggle:sender];
    else if ([phase isEqual:@"stopped"]) [self config:sender];
    else [self send:@{@"action":@"retry"}];
}

- (void)primary:(id)sender {
    if ([_state[@"phase"] isEqual:@"confirm"]) [self repair:sender];
    else if ([_state[@"binding"] boolValue] || [_state[@"initial"] boolValue]) [self config:sender];
    else [self send:@{@"action":@"start"}];
}

- (void)details:(id)sender {
    [dialog(@"问题详情", _state[@"message"], @"好", nil) runModal];
}

- (void)loginNotice:(id)sender {
    // 用户主动查看才展示详情，登录自启或收起到菜单栏时不抢占桌面焦点。
    // 提示不包含重启授权，也不会阻塞主线程继续接收主机状态。
    NSString *message = _state[@"notice"];
    if (!message.length || _window.attachedSheet) return;
    [dialog(@"桌面提示", message, @"好", nil)
        beginSheetModalForWindow:_window completionHandler:nil];
}

- (void)repair:(id)sender {
    BOOL update = sender == _update;
    NSString *reason = update ? _state[@"update"] : _state[@"message"];
    NSString *message = [reason stringByAppendingString:
        @"\n\n重启会关闭并重新打开 Codex App 或包含 Codex 的 ChatGPT 窗口，可能中断正在执行的任务。请先确认任务可以停止。"];
    if (!approve(update ? @"更新连接并重启桌面应用？" : @"修复连接并重启桌面应用？", message, @"确认重启"))
        return;
    // 取消不发送任何重启授权，仍然可以检查问题详情、重试或修改连接配置。
    [self send:update ? @{@"action":@"update"} : @{@"action":@"confirm", @"allow":@YES}];
}

// 仅在本次窗口生命周期内记住遮罩。状态推送可能来自换地址、服务重启或登录提示，
// 都要按当前选择重新显示，不能把后台到达的新码短暂赋给已隐藏的按钮。
- (void)refreshQr {
    NSString *encoded = [_state[@"phase"] isEqual:@"ready"] ? _state[@"qr"] : nil;
    NSData *data = encoded.length ? [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
    NSImage *image = data.length ? [[NSImage alloc] initWithData:data] : nil;
    BOOL visible = image && !_qrMasked;
    _qr.image = visible ? image : nil;
    _qr.hidden = _qrEye.hidden = !image;
    // 隐藏时扫码框只负责显示当前地址的二维码；再次点击才进入大图。
    // 没有有效图片时两种操作都不可用，复制链接仍由连接状态独立控制。
    _qr.enabled = image != nil;
    _qr.action = _qrMasked ? @selector(toggleQr:) : @selector(enlarge:);
    _zoom.enabled = visible;
    _zoom.hidden = !visible;
    _qr.accessibilityLabel = _qrMasked ? @"显示二维码" : @"放大连接二维码";
    _qrEye.glyph = _qrMasked ? @"closed-eye" : @"eye";
    _qrEye.toolTip = _qrEye.accessibilityLabel = _qrMasked ? @"显示二维码" : @"隐藏二维码";
    _qrEye.needsDisplay = _qr.needsDisplay = YES;
    _instruction.stringValue = image ? @"打开手机 App，点击「扫码连接」" :
                                       @"二维码暂不可用，请复制连接链接。";
}

- (void)toggleQr:(id)sender {
    if (_qrEye.hidden || _join.hidden) return;
    _qrMasked = !_qrMasked;
    [self refreshQr];
    [_window recalculateKeyViewLoop];
}

- (void)poll:(NSTimer *)timer {
    NSDictionary *state = request(@{@"action":@"poll"});
    // 后台清理结果可单独抵达，此时保留连接页原有的链接和扫码状态。
    if (state[@"uploads"]) [self renderUploads:state[@"uploads"]];
    NSString *phase = state[@"phase"];
    if (!phase) return;
    if ([phase isEqual:@"quit"]) {
        [timer invalidate];
        [NSApp replyToApplicationShouldTerminate:YES];
        return;
    }
    if (_quitting) return;
    _state = state;
    BOOL ready = [phase isEqual:@"ready"], stopped = [phase isEqual:@"stopped"];
    BOOL confirm = [phase isEqual:@"confirm"], failure = [phase isEqual:@"error"];
    BOOL binding = [state[@"binding"] boolValue];
    BOOL initialError = [state[@"initial"] boolValue];
    BOOL busy = !ready && !stopped && !confirm && !failure;
    _status.stringValue = @{@"starting":@"正在准备连接", @"ready":@"服务已就绪",
        @"stopping":@"正在停止服务", @"stopped":@"服务已停止", @"repairing":@"正在修复连接",
        @"error":binding ? @"连接需要修复" : @"需要手动处理", @"confirm":@"连接需要修复"}[phase] ?: @"";
    _menuStatus.title = [@"Codex Remote · " stringByAppendingString:_status.stringValue];
    _notice.hidden = !ready || ![state[@"notice"] length];
    if (!_notice.hidden)
        _menuStatus.title = [_menuStatus.title stringByAppendingString:@" · 有桌面提示"];
    _item.button.toolTip = _menuStatus.title;
    _menuToggle.title = ready ? @"停止服务" : initialError ? @"检查连接配置" :
        confirm ? @"查看连接问题" : @"启动服务";
    _menuToggle.enabled = !busy;
    _poster.transmitting = ready || busy;
    _dot.fill = rgb(ready ? 0x13b67f : stopped ? 0x85879c : busy ? 0x846eff : 0xf4972c);
    _dot.needsDisplay = _poster.needsDisplay = YES;
    _service.hidden = busy || (failure && !binding);
    _service.title = ready ? @"停止服务" : stopped ? @"连接配置" : @"重试连接";
    _service.glyph = ready ? @"stop" : stopped ? @"slider.horizontal.3" : @"arrow.clockwise";
    _attachmentsNav.enabled = _preferencesNav.enabled = _configNav.enabled = _settings.enabled = !busy;
    if (_page == CRAttachments && (!ready || ![_uploadState[@"directory"] length])) [self refreshUploads:nil];
    _link = state[@"link"];
    _copyLink.enabled = ready && _link.length;
    _copyLink.title = @"复制连接链接";
    [NSObject cancelPreviousPerformRequestsWithTarget:_copyLink];
    [self refreshQr];
    if (ready) {
        BOOL update = [state[@"update"] length] > 0;
        _update.hidden = !update;
        _heading.frame = NSMakeRect(0, update ? 75 : 32, 360, 39);
        _instruction.frame = NSMakeRect(0, update ? 114 : 79, 360, 27);
        _qr.frame = update ? NSMakeRect(80, 150, 200, 200) : NSMakeRect(69, 127, 222, 222);
        // 有更新提示时扫码框会缩小并下移，两枚按钮始终贴着框外缘，避开白色静区。
        CGFloat toolsX = NSMaxX(_qr.frame) + 8;
        _qrEye.frame = NSMakeRect(toolsX, NSMinY(_qr.frame), 32, 32);
        _zoom.frame = NSMakeRect(toolsX, NSMaxY(_qr.frame) - 32, 32, 32);
        _addresses.title = state[@"addresses"][[state[@"index"] unsignedIntegerValue]];
        _addresses.toolTip = _addresses.title;
        NSString *host = [NSURL URLWithString:_addresses.title].host.lowercaseString;
        BOOL loop = [host isEqual:@"localhost"] || [host hasPrefix:@"127."] ||
                    [host isEqual:@"::1"] || [host isEqual:@"[::1]"];
        _addresses.glyph = loop ? @"laptopcomputer" :
            [_addresses.title isEqual:state[@"custom"]] ? @"globe" : @"wifi";
        _hint.textColor = loop ? pair(0xaa5305, 0xffba76) : muted();
        _hint.stringValue = loop ? @"该地址仅限本机，请选择手机可访问的地址" :
                                  @"二维码和链接含访问口令，请勿分享";
    } else {
        _addresses.title = @"";
        _addresses.toolTip = nil;
        _emptyTitle.stringValue = stopped ? @"等待启动服务" : initialError ? @"请检查连接配置" :
            binding ? @"监听地址或端口不可用" :
            confirm ? @"暂时无法连接" : failure ? @"连接未成功" : _status.stringValue;
        _detail.stringValue = confirm ? @"共享连接需要修复。修复前将请你确认是否重启桌面应用。" :
            failure && !binding && !initialError ? @"请检查本机 Codex App 的安装与连接状态，查看问题详情后再重试。" :
            state[@"message"] ?: @"";
        _action.title = stopped ? @"启动服务" : initialError ? @"检查连接配置" : binding ? @"修改连接配置" :
            confirm ? @"一键修复" : @"重试连接";
        _action.glyph = stopped ? @"play" : (initialError || binding) ? @"slider.horizontal.3" :
            confirm ? @"wrench" : @"arrow.clockwise";
        _action.hidden = busy;
        _details.hidden = !failure && !confirm;
    }
    if (busy) [_spinner startAnimation:nil]; else [_spinner stopAnimation:nil];
    if (_page == CRConfiguration) [self updateForm];
    [self showPage:_page];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (!_quitting) {
        if (![self canLeave]) return NSTerminateCancel;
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

- (void)pickAddress:(id)sender {
    // 显示和索引分离，两个入口地址相同时仍然可精确选中，菜单文本不携带口令。
    NSMenu *menu = [NSMenu new];
    NSArray *addresses = _state[@"addresses"];
    BOOL custom = [_state[@"custom"] length] > 0;
    for (NSUInteger i = 0; i < addresses.count; i++) {
        BOOL manual = custom && i + 1 == addresses.count;
        NSString *title = manual ? [addresses[i] stringByAppendingString:@"（自定义）"] : addresses[i];
        NSMenuItem *option = [menu addItemWithTitle:title action:@selector(selectAddress:) keyEquivalent:@""];
        option.target = self;
        option.tag = i;
        option.state = i == [_state[@"index"] unsignedIntegerValue] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:custom ? @"编辑自定义地址…" : @"自定义地址…"
                    action:@selector(custom:) keyEquivalent:@""].target = self;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, 0) inView:_addresses];
}

- (void)selectAddress:(NSMenuItem *)sender {
    [self send:@{@"action":@"select", @"index":@(sender.tag)}];
}

- (void)copyLink:(id)sender {
    if (!_link.length) return;
    NSPasteboard *clipboard = NSPasteboard.generalPasteboard;
    [clipboard clearContents];
    [NSObject cancelPreviousPerformRequestsWithTarget:_copyLink];
    _copyLink.title = [clipboard setString:_link forType:NSPasteboardTypeString] ? @"已复制" : @"复制失败";
    [_copyLink performSelector:@selector(setTitle:) withObject:@"复制连接链接" afterDelay:1.5];
}

- (void)enlarge:(id)sender {
    if (_qrMasked || _join.hidden || !_qr.image) return;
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
    address.stringValue = _state[@"custom"] ?: @"";
    address.placeholderString = @"https://remote.example.com:8443/";
    alert.accessoryView = address;
    alert.window.initialFirstResponder = address;
    while ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *error = request(@{@"action": @"custom", @"address": address.stringValue})[@"error"];
        if (!error) { [self poll:nil]; break; }
        alert.informativeText = error;
    }
}

- (BOOL)changed {
    return _configuration && (![_host.stringValue isEqual:_configuration[@"host"]] ||
        ![_port.stringValue isEqual:_configuration[@"port"]] ||
        ![_password.stringValue isEqual:_configuration[@"password"]]);
}

- (BOOL)canLeave {
    if (![self changed]) return YES;
    [self show:nil];
    return approve(@"放弃未保存的修改？", @"将保留上次生效的连接配置。", @"放弃修改");
}

- (void)settings:(id)sender {
    if (!_settings.enabled || NSApp.modalWindow || ![self canLeave]) return;
    [self refreshLogin];
    [self showPage:CRPreferences];
}

- (void)config:(id)sender {
    if (_page != CRConfiguration && _configNav.enabled) [self reload:sender];
}

- (void)attachments:(id)sender {
    if (!_attachmentsNav.enabled || NSApp.modalWindow || ![self canLeave]) return;
    [self showPage:CRAttachments];
    [self refreshUploads:nil];
}

- (void)renderUploads:(NSDictionary *)state {
    _uploadState = state;
    _uploadSummary.stringValue = state[@"summary"] ?: @"无法统计附件";
    _uploadMessage.stringValue = state[@"message"] ?: state[@"error"] ?: @"";
    _openUploads.enabled = [state[@"directory"] length] > 0;
    _retention.enabled = _refreshUploads.enabled = _openUploads.enabled && ![state[@"busy"] boolValue];
    _clearUploads.enabled = _retention.enabled && [state[@"canClear"] boolValue];
    _retention.selectedSegment = [@[@0, @7, @30, @90] indexOfObject:state[@"days"] ?: @0];
}

- (void)refreshUploads:(id)sender {
    [self renderUploads:request(@{@"action":@"uploads", @"command":@"refresh"})];
}

- (void)openUploads:(id)sender {
    NSString *directory = _uploadState[@"directory"];
    if (directory.length && ![NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:directory isDirectory:YES]])
        _uploadMessage.stringValue = @"无法打开附件文件夹，请检查目录权限。";
}

- (void)retentionChanged:(NSSegmentedControl *)sender {
    if (sender.selectedSegment < 0) return;
    NSNumber *days = @[@0, @7, @30, @90][sender.selectedSegment];
    // 控件先切回已经落盘的值。取消、写入失败或确认期间服务停止都不能误显示新期限。
    [self renderUploads:_uploadState];
    if (!_retention.enabled || [days isEqual:_uploadState[@"days"]]) return;
    NSString *message = [NSString stringWithFormat:
        @"将立即并定期删除上传已满 %@ 天的附件。历史消息中的附件可能无法再打开，删除后无法恢复。", days];
    if (days.integerValue && !approve(@"启用自动清理？", message, @"确认启用")) return;
    [self renderUploads:request(@{@"action":@"uploads", @"command":@"retain", @"days":days})];
}

- (void)clearUploads:(id)sender {
    if (!_clearUploads.enabled) return;
    NSNumber *revision = _uploadState[@"revision"];
    if (!revision) return;
    NSString *message = [NSString stringWithFormat:
        @"本次统计为 %@。将清理其中所有可清理的附件，包括未到期的文件。历史消息仍会保留，已删除的附件无法恢复。", _uploadSummary.stringValue];
    if (approve(@"清理本机附件？", message, @"确认清理"))
        [self renderUploads:request(@{@"action":@"uploads", @"command":@"clear", @"revision":revision})];
}

- (void)back:(id)sender {
    if ([self canLeave]) [self showPage:CRConnection];
}

- (void)exit:(id)sender {
    [self show:nil];
    if (approve(@"退出 Codex Remote？", @"手机将断开连接，电脑上的任务会继续运行。", @"退出程序"))
        [NSApp terminate:nil];
}

- (void)conceal {
    if (_visiblePassword.hidden) return;
    [_window makeFirstResponder:nil];
    _password.stringValue = _visiblePassword.stringValue;
    _visiblePassword.stringValue = @"";
    _visiblePassword.hidden = YES;
    _password.hidden = NO;
    _reveal.glyph = @"eye";
    _reveal.toolTip = _reveal.accessibilityLabel = @"显示口令";
    _reveal.needsDisplay = YES;
}

- (void)windowDidResignKey:(NSNotification *)notification {
    [self conceal];
}

- (void)reveal:(id)sender {
    if (!_visiblePassword.hidden) {
        [self conceal];
        [_window makeFirstResponder:_password];
        return;
    }
    [_window makeFirstResponder:nil];
    _visiblePassword.stringValue = _password.stringValue;
    _visiblePassword.hidden = NO;
    _password.hidden = YES;
    _reveal.glyph = @"eye.slash";
    _reveal.toolTip = _reveal.accessibilityLabel = @"隐藏口令";
    _reveal.needsDisplay = YES;
    [_window makeFirstResponder:_visiblePassword];
}

- (void)reload:(id)sender {
    if (![self canLeave]) return;
    NSDictionary *config = request(@{@"action":@"settings"});
    if (config[@"error"]) {
        [dialog(@"无法读取设置", config[@"error"], @"好", nil) runModal];
        return;
    }
    [self conceal];
    _configuration = config;
    _host.stringValue = config[@"host"];
    _port.stringValue = config[@"port"];
    _password.stringValue = config[@"password"];
    [self showError:nil forInput:nil];
    [self updateForm];
    [self showPage:CRConfiguration];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == _visiblePassword) _password.stringValue = _visiblePassword.stringValue;
    // 显示和隐藏口令共用同一份草稿。修改无关字段时仍保留原来的错误提示。
    NSTextField *input = notification.object == _visiblePassword ? _password : notification.object;
    if (!_invalidInput || input == _invalidInput) [self showError:nil forInput:nil];
    [self updateForm];
}

- (void)showError:(NSString *)message forInput:(NSTextField *)input {
    // 字段校验失败时就地替换对应的说明，不挤动下方控件。文件冲突等全局错误另占一行。
    _invalidInput = input;
    BOOL network = input == _host || input == _port;
    _networkHelp.stringValue = network ? message : @"0.0.0.0 监听所有 IPv4 网卡，127.0.0.1 仅限本机。";
    _networkHelp.alignment = input == _port ? NSTextAlignmentRight : NSTextAlignmentLeft;
    _networkHelp.textColor = network ? danger() : muted();
    _passwordHelp.stringValue = input == _password ? message :
        @"固定口令需 12–512 个字符。留空时，每次启动服务会生成新口令。";
    _passwordHelp.textColor = input == _password ? danger() : muted();
    _formError.stringValue = input ? @"" : (message ?: @"");
}

- (void)updateForm {
    // 恢复提示属于编辑状态，不能算作一次输入变更。用户可以直接确认默认值，
    // 也可以原样离开，不会被误报有待保存的修改，重新加载前也不会写入磁盘。
    BOOL recovery = [_configuration[@"recovery"] boolValue];
    _save.enabled = _configNav.enabled && (recovery || [self changed]);
    BOOL random = !_password.stringValue.length;
    BOOL changed = ![_password.stringValue isEqual:_configuration[@"password"]];
    _effect.textColor = recovery ? pair(0xaa5305, 0xffba76) : muted();
    _effect.stringValue = recovery ? @"无法读取原设置，已填入默认值。\n请核对地址、端口和口令，保存后将按当前设置启动服务。" :
        random ? @"重启将生成新口令，旧链接失效。请重新扫码，电脑上的任务会继续运行。" :
        changed ? @"口令已更改。重启后请用新口令连接，电脑上的任务会继续运行。" :
        @"重启服务会短暂断开手机连接，电脑上的任务会继续运行。";
    // 口令模式和恢复提示会改变文案行数，按实际换行高度与信息图标对齐。
    NSRect bounds = _effect.superview.bounds;
    NSRect text = NSMakeRect(NSMinX(_effect.frame), 0, NSWidth(_effect.frame), NSHeight(bounds));
    text.size.height = ceil([_effect.cell cellSizeForBounds:text].height);
    text.origin.y = floor(NSMidY(bounds) - NSHeight(text) / 2);
    _effect.frame = text;
}

- (BOOL)submitForm:(NSString *)action {
    NSDictionary *result = request(@{@"action":action, @"host":_host.stringValue,
        @"port":_port.stringValue, @"password":_password.stringValue});
    if (result[@"error"]) {
        // 参数校验、端口预检或磁盘版本冲突都保留原服务和当前草稿，只聚焦错误字段。
        NSString *field = result[@"field"] ?: @"";
        NSTextField *input = @{@"host":_host, @"port":_port, @"password":_password}[field];
        [self showError:result[@"error"] forInput:input];
        if (input.enabled) [_window makeFirstResponder:input];
        return NO;
    }
    return YES;
}

- (void)save:(id)sender {
    [self conceal];
    [_window makeFirstResponder:nil];
    BOOL recovery = [_configuration[@"recovery"] boolValue];
    if ((!recovery && ![self changed]) || ![self submitForm:@"validate"]) return;
    NSString *title = recovery ? @"确认使用当前设置恢复连接？" : @"保存并重启服务？";
    if (!approve(title, _effect.stringValue, @"保存并重启")) return;
    if (![self submitForm:@"save"]) return;
    [self showPage:CRConnection];
    [self poll:nil];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    [self refreshLogin];
}

- (void)refreshLogin {
    if (!_login) return;
    _login.enabled = [NSBundle.mainBundle.bundlePath.pathExtension isEqualToString:@"app"];
    if (!_login.enabled) {
        _loginInfo.stringValue = @"请通过安装好的应用设置登录项。";
        return;
    }
    SMAppServiceStatus status = SMAppService.mainAppService.status;
    BOOL pending = status == SMAppServiceStatusRequiresApproval;
    _loginInfo.stringValue = pending ? @"请在系统设置中批准登录项。" : @"登录系统后自动启动并收起到菜单栏";
    _login.state = pending || status == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)login:(NSSwitch *)sender {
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

void cr_run(bool tray, const char *version) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        // NSApplication.delegate 是弱引用，控制器必须存活到整个消息循环结束。
        __attribute__((objc_precise_lifetime)) RemoteController *controller = [RemoteController new];
        controller.tray = tray;
        controller.version = [NSString stringWithUTF8String:version];
        NSApp.applicationIconImage = brandIcon(512);
        NSApp.delegate = controller;
        [NSApp run];
        NSApp.delegate = nil;
    }
}
