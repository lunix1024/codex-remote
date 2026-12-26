import { RemoteError, str } from '../network/Remote';
import { Workbench } from '../services/Workbench';
import { accent, fill, muted, paper, ink, bad, Glyph, Bar, Primary } from './Palette';
import { uiText } from './Typography';

// 只浏览远端主机许可的目录。当前页返回的是已加载的规范化路径，具体项目名和
// 最终提交均留在新建页，因此返回、搜索和重新选目录不会触发远程写操作。
@Component
export struct Directory {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @Prop initial: string = '';
  onChoose: (path: string) => void = () => {};
  @State private current: string = '';
  @State private parentPath: string = '';
  @State private field: string = '';
  @State private query: string = '';
  @State private error: string = '';
  @State private folders: string[] = [];
  @State private loading: boolean = false;
  private revision: number = 0;
  private list: Scroller = new Scroller();

  aboutToAppear(): void { this.open(this.initial); }
  aboutToDisappear(): void { this.revision++; }

  private async open(input: string): Promise<void> {
    const client = this.w.api;
    if (!client) return;
    const revision = ++this.revision;
    const path = input.startsWith('/') ? input : input.trim();
    this.field = path;
    this.query = '';
    this.error = '';
    this.loading = true;
    try {
      const page = await client.json('/api/project-directories?path=' + encodeURIComponent(path));
      if (revision !== this.revision || this.w.api !== client) return;
      if (!Array.isArray(page['directories']) || typeof page['path'] !== 'string') {
        throw new RemoteError('主机未返回可用的目录，请重试。');
      }
      this.current = str(page, 'path');
      this.parentPath = str(page, 'parent');
      this.field = this.current;
      this.folders = (page['directories'] as string[]).filter((entry: string) => typeof entry === 'string' && !!entry);
    } catch (e) {
      if (revision === this.revision && this.w.api === client) {
        this.error = e instanceof RemoteError ? e.message : '未能读取目录，请检查主机连接。';
      }
    } finally {
      if (revision === this.revision) this.loading = false;
    }
  }

  private go(path: string): void {
    this.getUIContext().getFocusController().clearFocus();
    this.open(path);
  }

  private child(name: string): string {
    if (!this.current) return name;
    const sep = this.current.startsWith('/') ? '/' : '\\';
    return this.current + (this.current.endsWith(sep) ? '' : sep) + name;
  }

  private matches(): string[] {
    const key = this.query.trim().toLowerCase();
    return key ? this.folders.filter((name: string) => name.toLowerCase().includes(key)) : this.folders;
  }

  private selectable(): boolean {
    // 手输路径必须先按“前往”确认，根目录、上次失败前的目录和仍在加载的路径不可选。
    return !!this.current && !!this.parentPath && this.parentPath !== this.current &&
      this.field === this.current && !this.error && !this.loading && this.w.connected();
  }

  @Builder
  private entry(name: string, icon: Resource, onTap: () => void) {
    Row({ space: 14 }) {
      Glyph({ icon: icon, side: 21, colorValue: accent(this.dark) })
      // 目录名可能是一整段没有空格的工程编号。允许在字符间断行，把宽度留给名称，
      // 同时保留两侧图标；整行设最小高度，大字号的第二行可以向下撑开。
      Text(name).layoutWeight(1).fontSize(uiText(16)).letterSpacing(0.25).lineHeight(uiText(16) * 1.5)
        .fontColor(ink(this.dark)).maxLines(2).wordBreak(WordBreak.BREAK_ALL)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Glyph({ icon: $r('app.media.ic_chevron'), side: 16, colorValue: muted(this.dark) })
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .accessibilityGroup(true).onClick(onTap)
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.End }) {
        Bar({ dark: this.dark, caption: '选择文件夹', onBack: () => { this.w.page = 'new'; } })
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_computer'), side: 21, colorValue: ink(this.dark) })
        }.width(44).height(44).backgroundColor(Color.Transparent).margin({ right: 8 })
          .accessibilityText('我的电脑').onClick(() => this.go(''))
      }.width('100%')
      Column({ space: 10 }) {
        Row() {
          TextInput({ text: this.field, placeholder: '输入或粘贴电脑路径' }).height(48).layoutWeight(1)
            .fontSize(uiText(16)).letterSpacing(0.25).fontColor(ink(this.dark))
            .placeholderColor(muted(this.dark)).placeholderFont({ size: uiText(16) })
            .backgroundColor(Color.Transparent).enabled(!this.loading)
            .enterKeyType(EnterKeyType.Go).onChange((v: string) => { this.field = v; })
            .onSubmit(() => this.go(this.field))
          Button('前往').height(48).fontSize(uiText(14)).fontWeight(FontWeight.Medium)
            .fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
            .enabled(!this.loading).onClick(() => this.go(this.field))
        }.backgroundColor(fill(this.dark)).width('100%').borderRadius(14)
        if (this.loading) {
          Column() { LoadingProgress().width(26).height(26).color(accent(this.dark)) }.layoutWeight(1).padding(16)
        } else if (this.error) {
          Column({ space: 14 }) {
            Text(this.error).fontColor(bad(this.dark)).fontSize(uiText(14)).letterSpacing(0.25)
              .lineHeight(uiText(14) * 1.43).wordBreak(WordBreak.BREAK_ALL)
            Button('重试').height(48).fontSize(uiText(14)).fontWeight(FontWeight.Medium)
              .fontColor(accent(this.dark)).backgroundColor(fill(this.dark))
              .onClick(() => this.go(this.field))
          }.layoutWeight(1).padding(16)
        } else {
          if (this.current) {
            Row() {
              Glyph({ icon: $r('app.media.ic_search'), side: 18, colorValue: muted(this.dark) })
              TextInput({ text: this.query, placeholder: '搜索当前目录' }).height(48).layoutWeight(1)
                .fontColor(ink(this.dark)).fontSize(uiText(16)).letterSpacing(0.25).backgroundColor(Color.Transparent)
                .placeholderColor(muted(this.dark)).placeholderFont({ size: uiText(16) })
                .cancelButton({ style: CancelButtonStyle.INPUT }).onChange((value: string) => {
                  this.query = value;
                  this.list.scrollToIndex(0, false);
                })
            }.backgroundColor(fill(this.dark)).padding({ left: 14 }).width('100%').borderRadius(14)
          }
          List({ scroller: this.list }) {
            ListItem() {
              if (this.current) {
                this.entry('返回上一级', $r('app.media.ic_up'), () => { this.go(this.parentPath); })
              } else {
                Text('我的电脑').fontColor(muted(this.dark)).fontSize(uiText(16)).letterSpacing(0.25)
                  .lineHeight(uiText(16) * 1.5).padding(16)
              }
            }
            if (!this.matches().length) {
              ListItem() {
                Text(this.query.trim() ? '没有匹配的文件夹' : this.current ? '没有子文件夹' : '没有可用磁盘')
                  .fontSize(uiText(14)).lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
                  .fontColor(muted(this.dark)).padding(16)
              }
            }
            ForEach(this.matches(), (name: string) => {
              ListItem() {
                this.entry(name, this.current ? $r('app.media.ic_folder') : $r('app.media.ic_computer'),
                  () => { this.go(this.child(name)); })
              }
            }, (name: string) => this.child(name))
          }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          if (this.current) {
            Text(this.current).fontSize(uiText(12)).lineHeight(uiText(12) * 1.33).letterSpacing(0.25)
              .fontColor(muted(this.dark)).maxLines(2).wordBreak(WordBreak.BREAK_ALL)
              .textOverflow({ overflow: TextOverflow.Ellipsis }).copyOption(CopyOptions.LocalDevice)
          }
        }
        Primary({ caption: '选择此文件夹', dark: this.dark, ready: this.selectable(),
          onTap: () => { if (this.selectable()) this.onChoose(this.current); } })
      }.width('100%').constraintSize({ maxWidth: 640 }).padding(16).layoutWeight(1)
    }.height('100%').width('100%').backgroundColor(paper(this.dark))
  }
}
