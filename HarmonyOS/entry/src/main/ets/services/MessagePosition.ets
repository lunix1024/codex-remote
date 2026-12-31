// 会话与 Dot 共用同一套定位逻辑。Scroll 的百分比偏移基于窗口高度，
// 不能用 100% 表示任意长对话的末尾。只在尺寸确定后按实际可滚距离跳转。
export class MessagePosition {
  readonly scroll: Scroller = new Scroller();
  private content: number = 0;
  private viewport: number = 0;
  private following: boolean = true;
  private previousFirst: string = '';

  // 内容和视口的尺寸回调没有固定的先后顺序。首屏先完成布局，在两个尺寸都
  // 非零时立即定位，再允许显示。本来就只有一屏的对话也必须直接显示。
  measure(height: number, isContent: boolean, first: string = ''): boolean {
    if (!Number.isFinite(height) || height <= 0) return false;
    if (isContent) {
      const added = height - this.content;
      this.content = height;
      if (this.previousFirst && this.previousFirst !== first) {
        // 加载历史时只补偿头部新增的内容。请求期间末尾有流式更新、键盘伸缩
        // 或请求失败都不会提前消费本次补偿，也无需靠固定延时猜测布局时机。
        this.previousFirst = '';
        if (added > 0) this.jump(this.scroll.currentOffset().yOffset + added);
      }
    } else {
      this.viewport = height;
    }
    if (!this.content || !this.viewport) return false;
    if (this.following) this.latest();
    return true;
  }

  // 布局和滚动偏移都会按物理像素取整，末尾不足 1 vp 的误差不显示跳转入口。
  atEnd(offset: number): boolean {
    return offset >= this.content - this.viewport - 1;
  }

  private jump(offset: number): void {
    const end = Math.max(0, this.content - this.viewport);
    this.scroll.scrollTo({ xOffset: 0, yOffset: Math.min(end, Math.max(0, offset)), animation: false });
  }

  // 目录跳转和恢复阅读位置都属于用户主动阅读，不开启自动跟底。
  // 让后续键盘动画、流式补字沿用同一个跟随判断。
  seek(offset: number): void {
    this.previousFirst = '';
    this.following = false;
    this.jump(offset);
  }

  latest(): void {
    this.following = true;
    this.previousFirst = '';
    if (this.content && this.viewport) this.jump(this.content - this.viewport);
  }

  // 接触向上翻阅时立即停止跟随，不等惯性滑动结束。自动定位和边缘回弹
  // 不代表用户正在翻阅，不能反过来切断后续的消息跟随。
  reading(delta: number, state: ScrollState, source: ScrollSource): boolean {
    if (delta >= 0 || state === ScrollState.Idle || source === ScrollSource.SCROLLER ||
      source === ScrollSource.EDGE_EFFECT) return false;
    // 弹簧允许手指把内容拖出可滚范围，松手前这些事件仍是 DRAG。
    // 不足一屏没有历史可翻，长对话从底部越界处往回拉也可能尚未离开末尾。
    // 只有下一帧会真正翻入历史时才停止跟随，避免回弹后误显示「回到最新消息」。
    const end = this.content - this.viewport;
    if (end <= 0 || (this.following && this.scroll.currentOffset().yOffset + delta >= end)) return false;
    this.following = false;
    return true;
  }

  reachedEnd(): void {
    if (!this.previousFirst) this.following = true;
  }

  beforeHistory(first: string): void {
    this.following = false;
    this.previousFirst = first;
  }

  afterHistory(first: string): void {
    if (this.previousFirst === first) this.previousFirst = '';
  }
}
