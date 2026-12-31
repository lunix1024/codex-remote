import { common } from '@kit.AbilityKit';
import { Row as Data, str, parseConnection, RemoteError } from '../network/Remote';
import { uiText } from './Typography';
import { pageFade } from './Motion';
import { Workbench } from '../services/Workbench';
import { accent, ink, muted, fill, line, paper, bad, good, tint, action, Glyph, Primary, TabHeading } from './Palette';

@Component
export struct Access {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  // 同一组件分别由登录页和主机管理页持有。登录成功切换页面时，旧视图可能尚未
  // 销毁，不能以瞬时的 api 状态将登录页重建成管理页。连接操作仍以工作台为准。
  @Prop managing: boolean = false;
  // quick 用于登录页、顶部主机名、新建会话中的快捷切换。外层页面决定去向，
  // 本组件只有用户关闭、选中当前主机或鉴权成功后才通知外层收起。
  @Prop quick: boolean = false;
  onClose: () => void = () => {};
  @State private quickOpen: boolean = false;
  @State private panelOpen: boolean = false;
  @State private switching: boolean = false;
  @State private compact: boolean = false;
  @State address: string = '';
  @State password: string = '';
  @State remark: string = '';
  @State editing: boolean = false;
  @State scanning: boolean = false;
  @State private editingHost: Data = {};

  // 原始主机只标识本次编辑对象。密码框始终为空起步，系统资产不会回填到组件。
  private sameHost(): boolean {
    if (!str(this.editingHost, 'id') || this.hasParams()) return false;
    try {
      return str(parseConnection(this.address), 'address') === str(this.editingHost, 'address');
    } catch (_) {
      // 地址正在逐字编辑，提交前不弹出格式错误。
      return false;
    }
  }

  private renameOnly(): boolean {
    // 手动口令允许包含首尾空格，只有真正的空字符串代表不变。
    return this.password === '' && this.sameHost();
  }

  private closeEditor(): void {
    if (this.w.busy) return;
    this.panelOpen = false;
    this.editing = false;
    this.editingHost = {};
    this.address = '';
    this.password = '';
    this.remark = '';
  }

  private hasParams(): boolean {
    return this.address.includes('?') || this.address.includes('#');
  }

  // 输入法和外接键盘可能逐字符送入链接。看到问号就截断会把后续 token=... 拼在
  // 端口后面，遇到首个有效字符就解析还会截断较长或带百分号编码的口令。编辑期间
  // 仅开启密码遮罩，等失焦或提交才拆分。任何地址修改都先作废已分离的旧口令。
  private change(raw: string): void {
    if (raw === this.address) return;
    this.password = '';
    if (this.hasParams()) {
      // 在参数仍未拆分时修改了主机或端口，也必须丢弃原来的参数。若仅删除了
      // 分隔符，不允许残留的 token 文本因退出密码模式而重新显示在地址栏。
      const before = this.address.split(new RegExp('[?#]'))[0];
      const after = raw.split(new RegExp('[?#]'))[0];
      if (before !== after) {
        // 即便原链接同时含有 ? 和 #，删除第一个分隔符也不能让参数名值混进主机。
        const merged = after.includes('=') || after.includes('&') || (after.startsWith(before) && raw === after);
        this.address = merged ? before : after;
        return;
      }
    }
    this.address = raw;
  }

  // 完整粘贴直接在本地解析，阻止原生控件把含口令的原文插入普通文本框。
  // 解析失败不回显原文，也不保留之前的凭据；单独手填的口令不做 URL 解码。
  private splitLink(raw: string): boolean {
    try {
      const parsed = parseConnection(raw);
      this.address = str(parsed, 'address');
      this.password = str(parsed, 'token');
      return true;
    } catch (_) {
      this.address = '';
      this.password = '';
      this.w.show('链接无法识别，请重新粘贴完整链接。');
      return false;
    }
  }

  private async scan(host: Data = {}): Promise<void> {
    if (this.busy() || !this.w.files) return;
    this.scanning = true;
    try {
      const raw = await this.w.files.scan();
      if (!raw) return;
      const parsed = parseConnection(raw);
      if (!str(parsed,'token')) throw new RemoteError('请扫描主机连接二维码。');
      // 重新扫码只在原地址相同时沿用备注。扫描另一台电脑时先显示目标，
      // 由用户确认再切换，绝不将新设备的口令提交到原来的地址。
      const address = str(parsed,'address');
      if (this.managing) this.edit(str(host,'address') === address ? host : {});
      this.address = address;
      this.password = str(parsed,'token');
      if (!this.w.api || this.w.address() === address) this.submit();
    } catch (e) { this.w.error(e as Error); }
    finally { this.scanning = false; }
  }

  // 扫码和手动输入走同一路径。HTTPS 保持一步连接，HTTP 仅在首次录入时
  // 明确展示主机地址，便于识别贴错的链接，不在弹窗或历史记录中展示口令。
  private submit(): void {
    // 点击连接时输入框未必先失焦，必须先拆分，确保首次 HTTP 确认不会被跳过。
    if (this.hasParams() && !this.splitLink(this.address)) return;
    let address: string;
    try {
      address = str(parseConnection(this.address), 'address');
    } catch (e) { this.w.error(e as Error); return; }
    if (this.renameOnly()) {
      this.saveName(address);
      return;
    }
    if (str(this.editingHost, 'id') && !this.password) {
      this.w.show('主机地址已更改，请输入新地址的访问口令。');
      return;
    }
    const typed = this.address;
    if (address.startsWith('http://') && this.password && !this.w.hosts.some((host: Data) =>
      str(host, 'address') === address)) {
      this.getUIContext().showAlertDialog({
        title: '连接这台电脑？',
        message: address + '\n\nHTTP 会明文传输口令和消息。请确认设备和网络可信，建议使用 HTTPS。',
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: { value: '连接', action: () => {
          if (this.address === typed) this.connect();
        } }
      });
      return;
    }
    this.connect();
  }

  private async saveName(address: string): Promise<void> {
    const id = str(this.editingHost, 'id');
    if (await this.w.renameHost(id, address, this.remark)) this.closeEditor();
  }

  private async connect(): Promise<void> {
    const before = this.w.api;
    await this.w.login(this.address.trim(), this.password, this.remark);
    if (this.w.api && this.w.api !== before) {
      this.closeEditor();
      if (this.quick) this.onClose();
    }
  }

  private edit(host: Data): void {
    this.editingHost = host;
    this.address = str(host,'address');
    this.remark = str(host,'name');
    this.password = '';
    this.editing = true;
    this.panelOpen = true;
  }

  private busy(): boolean {
    return this.w.busy || this.w.writing || this.w.picking || this.scanning || this.switching;
  }

  private async openProject(): Promise<void> {
    // 只在用户点击时交给系统打开项目仓库。下载说明在登录前就能查看，
    // 外链不拼接输入框中的主机地址、连接口令或任何设备信息。
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await context.openLink('https://github.com/lunix1024/codex-remote');
    } catch (_) {
      this.w.show('无法打开项目页，请检查浏览器设置。');
    }
  }

  private current(host: Data): boolean {
    return !!this.w.api && this.w.address() === str(host, 'address');
  }

  private present(host: Data): boolean {
    // 面板存活期间可能经历断线重连或列表变更，二次确认时必须重新核对身份。
    return !!str(host, 'id') && this.w.hosts.some((item: Data) =>
      str(item, 'id') === str(host, 'id') && str(item, 'address') === str(host, 'address'));
  }

  private manage(host: Data): void {
    if (this.busy() || !this.present(host)) return;
    this.editingHost = host;
    this.editing = false;
    this.panelOpen = true;
  }

  private async choose(host: Data): Promise<void> {
    if (this.busy() || !this.present(host)) return;
    if (this.current(host)) {
      if (this.quick) this.onClose();
      return;
    }
    // 安全存储读取发生在 Workbench.busy 变为 true 之前。局部锁覆盖这段等待，
    // 防止双击两行发起并发切换；整个过程不把已保存的 Token 取回界面。
    this.switching = true;
    try {
      await this.w.switchHost(host);
      if (this.current(host)) {
        this.panelOpen = false;
        if (this.quick) this.onClose();
      } else if (this.present(host)) {
        // 凭据丢失或认证失败时保留名称、地址，让用户就地更新口令。
        this.edit(host);
      }
    } finally {
      this.switching = false;
    }
  }

  private confirmRemove(host: Data): void {
    if (this.busy() || !this.present(host)) return;
    const current = this.current(host);
    this.getUIContext().showAlertDialog({
      title: '删除主机？',
      message: '将删除「' + (str(host, 'name') || str(host, 'address')) + '」的地址和访问口令。' +
        (current ? '当前连接会断开。' : '') + '电脑上的会话会保留。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', fontColor: bad(this.dark), action: () => {
        if (this.busy() || !this.present(host) || current !== this.current(host)) return;
        this.panelOpen = false;
        this.w.remove(host);
      } }
    });
  }

  private displayAddress(host: Data): string {
    // 保存时已经规范化为服务根地址，列表仅省略协议。确认页仍展示完整 URL。
    return str(host, 'address').replace(new RegExp('^https?://', 'i'), '');
  }

  private rowTitle(host: Data): string {
    const name = str(host, 'name');
    return !name || name === str(host, 'address') ? this.displayAddress(host) : name;
  }

  private rowSubtitle(host: Data): string {
    const parts: string[] = [];
    if (this.rowTitle(host) !== this.displayAddress(host)) {
      parts.push(this.quick ? str(host, 'address') : this.displayAddress(host));
    }
    if (!this.quick && this.compact && this.current(host)) {
      parts.push(this.w.connected() ? '已连接' : '连接中断');
    }
    return parts.join('\n');
  }

  // 普通主机行对齐 Flutter 的 SelectionSummary，快捷列表对齐 ListTile。
  // 只换算字面与行高，保留图标和可点击范围。放大字号时地址允许折行。
  @Builder
  private hostRow(host: Data) {
    Row({ space: 8 }) {
      Row({ space: 13 }) {
        if (!this.quick) {
          Stack() {
            Glyph({ icon: $r('app.media.ic_computer'), side: 20,
              colorValue: this.current(host) ? accent(this.dark) : muted(this.dark) })
          }.width(38).height(38).borderRadius(13)
            .backgroundColor(this.current(host) ? tint(this.dark) : fill(this.dark))
        }
        Column({ space: 3 }) {
          Text(this.rowTitle(host)).fontSize(uiText(this.quick ? 16 : 15.5)).fontWeight(600)
            .letterSpacing(0.25).lineHeight(uiText(this.quick ? 16 : 15.5) * 1.35).fontColor(ink(this.dark))
            .maxLines(this.quick ? 1 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.rowSubtitle(host)) {
            Text(this.rowSubtitle(host)).fontSize(uiText(this.quick ? 14 : 13)).fontColor(muted(this.dark))
              .letterSpacing(0.25).lineHeight(uiText(this.quick ? 14 : 13) * 1.35)
              .maxLines(this.compact ? 3 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.current(host)) {
          if (!this.quick && !this.compact) {
            Text(this.w.connected() ? '已连接' : '连接中断').fontSize(uiText(13))
              .letterSpacing(0.25).lineHeight(uiText(13) * 1.35)
              .fontColor(this.w.connected() ? good(this.dark) : muted(this.dark))
          }
          Glyph({ icon: this.w.connected() ? $r('app.media.ic_done') : $r('app.media.ic_warn'), side: 19,
            colorValue: this.w.connected() ? (this.quick ? accent(this.dark) : good(this.dark)) : muted(this.dark) })
        } else if (!this.quick) {
          Glyph({ icon: $r('app.media.ic_chevron'), side: 16, colorValue: muted(this.dark) })
        }
      }.layoutWeight(1).constraintSize({ minHeight: 65 })
        .padding({ top: this.quick ? 10 : 14, bottom: this.quick ? 10 : 14 })
        .accessibilityGroup(true).accessibilitySelected(this.current(host)).enabled(!this.busy())
        .onClick(() => { if (this.quick) this.choose(host); else this.manage(host); })
      if (this.quick) {
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_more'), side: 20, colorValue: muted(this.dark) })
        }.width(44).height(44).backgroundColor(Color.Transparent).enabled(!this.busy())
          .accessibilityText('管理 ' + this.rowTitle(host)).onClick(() => this.manage(host))
      }
    }.width('100%').padding({ left: this.quick ? 12 : 3, right: this.quick ? 0 : 3 })
      .backgroundColor(this.quick && this.current(host) ? tint(this.dark) : Color.Transparent)
      .border({ radius: this.quick ? 14 : 0, width: { bottom: this.quick ? 0 : 0.5 }, color: line(this.dark) })
  }

  @Builder
  private savedHosts() {
    Column() {
      if (!this.quick || !this.w.hosts.length) {
        Text(this.w.hosts.length ? '已保存的电脑' : '还没有保存的电脑').fontColor(muted(this.dark))
          .fontWeight(FontWeight.Medium).fontSize(uiText(14)).letterSpacing(0.25)
          .lineHeight(uiText(14) * 1.4).margin({ top: 24, bottom: 10 })
      }
      ForEach(this.w.hosts, (host: Data) => {
        this.hostRow(host)
      }, (host: Data) => str(host, 'id') + '/' + str(host, 'name'))
      if (this.switching || this.w.busy) {
        Progress({ value: 100, type: ProgressType.Linear }).style({ strokeWidth: 2, enableScanEffect: true })
          .color(accent(this.dark)).width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private hostsPage() {
    Scroll() {
      Column() {
        TabHeading({ title: '主机', dark: this.dark })
        this.savedHosts()
        Primary({ caption: '扫码添加', scan: true, dark: this.dark, ready: !this.busy(),
          onTap: () => { this.scan(); } }).margin({ top: 22, bottom: 10 })
        Primary({ caption: '手动添加', dark: this.dark, ghost: true, ready: !this.busy(), onTap: () => this.edit({}) })
        if (this.w.api && !this.present(this.w.host)) {
          Button('退出登录').fontSize(uiText(14)).fontWeight(FontWeight.Medium).height(44)
            .backgroundColor(Color.Transparent).fontColor(accent(this.dark))
            .enabled(!this.busy()).onClick(() => { this.w.logout(); })
        }
      }.width('100%').constraintSize({ maxWidth: 760 }).alignItems(HorizontalAlign.Start)
        .padding({ left: 22, top: 18, right: 22, bottom: 20 })
    }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  @Builder
  private quickAction(label: string, icon: Resource, tap: () => void) {
    Row({ space: 4 }) {
      Glyph({ icon: icon, side: 18, colorValue: accent(this.dark) })
      Text(label).fontSize(uiText(14)).fontWeight(FontWeight.Medium).fontColor(accent(this.dark))
        .letterSpacing(0.25).lineHeight(uiText(14) * 1.4)
    }.constraintSize({ minHeight: 44 }).padding({ left: 6, right: 6 })
      .accessibilityGroup(true).enabled(!this.busy()).onClick(tap)
  }

  @Builder
  private quickPanel() {
    Column() {
      // 可换行布局让小屏和放大字号时仍然显示两个完整入口。
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween }) {
        Text('主机管理').fontSize(uiText(22)).fontWeight(600).lineHeight(uiText(22) * 1.3).fontColor(ink(this.dark))
        Row({ space: 4 }) {
          this.quickAction('添加主机', $r('app.media.ic_plus'), () => this.edit({}))
          this.quickAction('扫码添加', $r('app.media.ic_qr'), () => { this.scan(); })
        }
      }.width('100%').margin({ bottom: 12 })
      Scroll() {
        this.savedHosts()
      }.width('100%').align(Alignment.Top).layoutWeight(1).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      Row() {
        if (this.w.api) {
          this.quickAction('退出登录', $r('app.media.ic_power'), () => { this.onClose(); this.w.logout(); })
        }
        Blank()
        Button('关闭').fontSize(uiText(14)).fontWeight(FontWeight.Medium).height(44)
          .backgroundColor(Color.Transparent).fontColor(accent(this.dark))
          .enabled(!this.busy()).onClick(this.onClose)
      }.width('100%').padding({ top: 12, bottom: 26 })
    }.width('100%').height('100%').padding({ top: 6, left: 22, right: 22 })
  }

  @Builder
  private operation(label: string, icon: Resource, tap: () => void, danger: boolean = false) {
    Row({ space: 12 }) {
      Glyph({ icon: icon, side: 20, colorValue: danger ? bad(this.dark) : muted(this.dark) })
      Text(label).fontSize(uiText(16)).letterSpacing(0.25).lineHeight(uiText(16) * 1.5)
        .fontColor(danger ? bad(this.dark) : ink(this.dark)).layoutWeight(1)
    }.width('100%').constraintSize({ minHeight: 50 }).padding({ top: 10, bottom: 10 })
      .accessibilityGroup(true).enabled(!this.busy()).onClick(tap)
  }

  @Builder
  private hostActions() {
    Column() {
      Text(this.rowTitle(this.editingHost)).fontSize(uiText(16)).fontWeight(600)
        .lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
        .fontColor(ink(this.dark)).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(str(this.editingHost, 'address')).fontColor(muted(this.dark)).fontSize(uiText(14))
        .lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
        .wordBreak(WordBreak.BREAK_ALL).margin({ top: 4 })
      if (!this.current(this.editingHost) && this.w.api) {
        Text('连接成功后将断开与「' + this.w.label() + '」的连接。电脑上的任务会继续运行。')
          .fontColor(muted(this.dark)).fontSize(uiText(14)).letterSpacing(0.25)
          .lineHeight(uiText(14) * 1.43).margin({ top: 12 })
      }
      Divider().color(line(this.dark)).margin({ top: 16, bottom: 5 })
      this.operation('编辑主机', $r('app.media.ic_sliders'), () => this.edit(this.editingHost))
      this.operation('重新扫码', $r('app.media.ic_qr'), () => { this.scan(this.editingHost); })
      if (this.current(this.editingHost)) {
        this.operation('退出登录', $r('app.media.ic_power'), () => {
          if (!this.current(this.editingHost)) return;
          this.panelOpen = false;
          if (this.quick) this.onClose();
          this.w.logout();
        })
      }
      this.operation('删除主机', $r('app.media.ic_warn'), () => this.confirmRemove(this.editingHost), true)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private fieldLabel(label: string) {
    Text(label).fontSize(uiText(13)).fontWeight(FontWeight.Medium).fontColor(muted(this.dark))
      .letterSpacing(0.25).lineHeight(uiText(13) * 1.35).margin({ bottom: 6 })
  }

  // 标题、输入、辅助文字分层显示。输入值与占位符使用同一字号，避免聚焦或
  // 粘贴链接后字号突变。输入框保持 48 vp，系统的大字偏好仍由 fp 处理。
  @Builder
  private fields() {
    Column() {
      if (this.managing) {
        this.fieldLabel('主机名称（可选）')
        TextInput({ text: this.remark, placeholder: '例如：家里电脑' }).height(48).borderRadius(14)
          .fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
          .placeholderFont({ size: uiText(16) })
          .backgroundColor(fill(this.dark)).fontColor(ink(this.dark)).accessibilityText('主机名称')
          .placeholderColor(muted(this.dark)).enabled(!this.busy())
          .onChange((text: string) => { this.remark = text; }).margin({ bottom: 16 })
      }
      this.fieldLabel('主机地址')
      TextInput({ text: this.address, placeholder: '输入地址或粘贴连接链接' }).height(48).borderRadius(14)
        .fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
        .placeholderFont({ size: uiText(16) })
        .backgroundColor(fill(this.dark)).fontColor(ink(this.dark)).placeholderColor(muted(this.dark))
        .accessibilityText('主机地址或完整连接链接')
        .type(this.hasParams() ? InputType.Password : InputType.Normal).showPasswordIcon(false).enableAutoFill(false)
        .onPaste((text: string, event: PasteEvent) => {
          if (!new RegExp('^https?://', 'i').test(text.trim()) || !event.preventDefault) return;
          event.preventDefault();
          this.splitLink(text);
        })
        .onBlur(() => { if (this.hasParams()) this.splitLink(this.address); })
        .enabled(!this.busy()).onChange((text: string) => this.change(text))
        .margin({ bottom: 16 })
      this.fieldLabel('访问口令')
      TextInput({ text: this.password, placeholder: this.sameHost() ? '留空不变' : '粘贴链接后自动填入' })
        .type(InputType.Password).showPasswordIcon(true).enableAutoFill(false).height(48).borderRadius(14)
        .fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
        .placeholderFont({ size: uiText(16) })
        .backgroundColor(fill(this.dark)).fontColor(ink(this.dark)).placeholderColor(muted(this.dark))
        .enabled(!this.busy()).onChange((text: string) => { this.password = text; })
        .enterKeyType(EnterKeyType.Done).onSubmit(() => { if (!this.busy()) this.submit(); })
      if (this.managing && this.renameOnly()) {
        Text('仅修改本机显示的名称，保留原口令和当前连接。')
          .fontSize(uiText(12)).fontColor(muted(this.dark)).lineHeight(uiText(12) * 1.4)
          .letterSpacing(0.25).margin({ top: 5 })
      }
      if (this.managing && this.w.notice) {
        // 底部面板覆盖工作台提示层，错误需在表单内可见。保留用户输入以便重试。
        Text(this.w.notice).fontSize(uiText(14)).fontColor(bad(this.dark)).lineHeight(uiText(14) * 1.43)
          .letterSpacing(0.25).margin({ top: 10 })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private hostPanel() {
    Column() {
      Text(this.editing ? (str(this.editingHost, 'id') ? '编辑主机' : '添加主机') :
        (this.current(this.editingHost) ? '当前主机' : '切换主机'))
        .fontColor(ink(this.dark)).fontSize(uiText(22)).fontWeight(600)
        .lineHeight(uiText(22) * 1.3).margin({ top: 8, bottom: 20 })
      Scroll() {
        // 保留原生底部面板和键盘避让，只有主机详情和编辑内容互换时淡入淡出。
        Stack({ alignContent: Alignment.TopStart }) {
          if (this.editing) {
            Column() { this.fields() }.width('100%').transition(pageFade())
          } else {
            Column() { this.hostActions() }.width('100%').transition(pageFade())
          }
        }.width('100%')
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      Row({ space: 10 }) {
        if (this.editing) {
          Blank()
          Button('取消', { type: ButtonType.Normal }).height(46).borderRadius(14).backgroundColor(Color.Transparent)
            .fontColor(accent(this.dark)).fontSize(uiText(14)).fontWeight(FontWeight.Medium)
            .enabled(!this.busy()).onClick(() => { this.panelOpen = false; })
          Button(this.renameOnly() ? (this.w.busy ? '保存中…' : '保存名称') :
            this.w.busy ? '正在连接…' : '保存并连接', { type: ButtonType.Normal })
            .height(46).borderRadius(14).backgroundColor(action(this.dark)).fontColor(Color.White)
            .fontSize(uiText(14)).fontWeight(FontWeight.Medium).enabled(!this.busy()).onClick(() => this.submit())
        } else if (this.current(this.editingHost)) {
          Primary({ caption: '关闭', ghost: true, dark: this.dark, ready: !this.busy(),
            onTap: () => { this.panelOpen = false; } })
        } else {
          Primary({ caption: this.switching ? '正在连接…' : '连接并切换', dark: this.dark, ready: !this.busy(),
            onTap: () => { this.choose(this.editingHost); } })
        }
      }.width('100%').padding({ top: 12, bottom: 26 })
    }.width('100%').height('100%').padding({ left: 22, right: 22 }).alignItems(HorizontalAlign.Start)
  }

  @Builder
  private loginHosts() {
    // 快捷管理独立持有自己的编辑字段。用户先输入登录口令再打开其他主机时，
    // 两份表单不会互相借用密码，取消后原有的未提交内容也不会丢失。
    Access({ w: this.w, dark: this.dark, managing: true, quick: true, onClose: () => { this.quickOpen = false; } })
  }

  // 把安装和手动查找口令的步骤收进帮助，保留页面上的公网连接安全提醒。
  private connectionHelp(): void {
    this.getUIContext().showAlertDialog({
      title: '如何连接主机',
      message: '在「开源项目」中选择 Windows 或 Mac 主机包，安装后在电脑上打开主机程序。\n\n' +
        '点击电脑上的二维码区域，用手机扫码。也可以在电脑上点「复制连接链接」，粘贴到主机地址。\n\n' +
        '手动连接时，可在主机的 .runtime/access.txt 查看访问口令。连接成功后，本机会记住主机和口令。请勿分享链接或口令。',
      confirm: { value: '知道了', action: () => {} }
    });
  }

  @Builder
  private loginPage() {
    Scroll() {
      Column() {
        Image($r('app.media.mark')).width(44).height(44).borderRadius(12)
        // 启动器和连接页共用应用名称。电脑端仍沿用开源项目名，提示用户按主机类型查找下载。
        Text($r('app.string.app_name')).fontWeight(600).fontSize(uiText(32)).lineHeight(uiText(32) * 1.25)
          .fontColor(ink(this.dark)).margin({ top: 24 })
        Text('先在电脑上打开主机程序，再扫描二维码。').fontSize(uiText(14)).lineHeight(uiText(14) * 1.43)
          .letterSpacing(0.25).fontColor(ink(this.dark)).margin({ top: 10, bottom: 24 })
        Primary({ caption: '扫码连接', dark: this.dark, scan: true, ready: !this.busy(),
          onTap: () => { this.scan(); } })
        Row({ space: 12 }) {
          Divider().layoutWeight(1).color(line(this.dark))
          Text('或手动连接').fontSize(uiText(14)).fontColor(muted(this.dark))
          Divider().layoutWeight(1).color(line(this.dark))
        }.width('100%').margin({ top: 22, bottom: 22 })
        this.fields()
        Primary({ caption: this.w.busy ? '正在连接…' : '连接主机', ready: !this.busy(), ghost: true,
          dark: this.dark, onTap: () => { this.submit(); } }).margin({ top: 20 })
        // 无需先登录或提供主机地址就可以查阅政策。放大字号时各入口允许换行。
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center }) {
          Button('主机管理').height(44).padding({ left: 6, right: 6 }).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
            .fontSize(uiText(14)).fontWeight(FontWeight.Medium)
            .enabled(!this.busy()).onClick(() => { this.quickOpen = true; })
            .bindSheet(this.quickOpen, this.loginHosts(), {
              height: 470, detents: [470, '88%'], preferType: SheetType.BOTTOM, backgroundColor: paper(this.dark),
              showClose: false, keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
              onWillDisappear: () => { this.quickOpen = false; }
            })
          Button('连接帮助').height(44).padding({ left: 6, right: 6 }).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
            .fontSize(uiText(14)).fontWeight(FontWeight.Medium).onClick(() => this.connectionHelp())
          Button('开源项目').height(44).padding({ left: 6, right: 6 }).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
            .fontSize(uiText(14)).fontWeight(FontWeight.Medium).accessibilityText('在浏览器打开 GitHub 开源项目')
            .enabled(!this.busy()).onClick(() => { this.openProject(); })
          Button('隐私政策').height(44).padding({ left: 6, right: 6 }).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
            .fontSize(uiText(14)).fontWeight(FontWeight.Medium)
            .enabled(!this.busy()).onClick(() => { this.w.privacyOpen = true; })
        }.width('100%').margin({ top: 12, bottom: 6 })
        Text('公网连接请使用 HTTPS 或加密 VPN。').width('100%').textAlign(TextAlign.Center)
          .fontSize(uiText(12)).fontColor(muted(this.dark)).lineHeight(uiText(12) * 1.4).letterSpacing(0.25)
      }.width('100%').constraintSize({ maxWidth: 496 }).alignItems(HorizontalAlign.Start)
        .padding({ left: 28, right: 28, top: 28, bottom: 28 })
    }.width('100%').height('100%').align(Alignment.Center).scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  build() {
    Column() {
      if (this.quick) { this.quickPanel() }
      else if (this.managing) { this.hostsPage() }
      else { this.loginPage() }
    }.width('100%').height('100%').backgroundColor(paper(this.dark))
      .onAreaChange((_before: Area, now: Area) => {
        this.compact = Number(now.width) < 350 || this.getUIContext().fp2px(13) > this.getUIContext().vp2px(17);
      })
      // 主机操作与编辑共用一层，点击编辑时直接替换内容，不会保留第二个待提交面板。
      // 系统返回、遮罩与下滑统一收起，动画结束才清空口令，避免字段在退场时闪动。
      .bindSheet(this.panelOpen, this.hostPanel(), {
        height: 472, detents: [472, '90%'], preferType: SheetType.BOTTOM, backgroundColor: paper(this.dark),
        showClose: false, keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
        onWillDismiss: (event: DismissSheetAction) => { if (!this.busy()) event.dismiss(); },
        onWillDisappear: () => { this.panelOpen = false; },
        onDisappear: () => { if (!this.panelOpen) this.closeEditor(); }
      })
  }
}
