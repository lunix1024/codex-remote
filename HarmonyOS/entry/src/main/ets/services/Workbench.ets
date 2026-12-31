import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { Remote, RemoteError, parseConnection, Row, str, flag, obj, rows } from '../network/Remote';
import { patch, merge, find, Timeline, capable, finalPlan, replyQuestion, settingsOf, phase } from './Timeline';
import { projectAt, projectFor, projectLabel, workspaceLabel } from './Projects';
import { reviewerLabel } from './SessionOptions';
import { suggestedQuestions } from './Questions';
import { Vault } from '../storage/Vault';
import { Attachments } from '../files/Attachments';

// 仅记录当前进程内的阅读坐标和轮次编号，不持久化文字、命令或附件。
// 首轮编号用于补齐历史页，目标轮次内的相对偏移可抵消头部新增消息的高度。
export class ReadingMark {
  first: string = '';
  count: number = 0;
  turn: string = '';
  relative: number = 0;
  reply: string = '';
  replyOffset: number = 0;
  offset: number = 0;
  last: string = '';
}

// 主机、选中会话和事件订阅各有独立的生命周期。界面只读取当前工作台，任何晚到的
// HTTP 回调先核对所属的主机和会话对象，避免切换期间显示另一台电脑的结果。
@Observed
export class Workbench {
  private vault: Vault = new Vault();
  files?: Attachments;
  api?: Remote;
  hosts: Row[] = [];
  host: Row = {};
  status: Row = {};
  options: Row = {};
  newSettings: Row = {};
  private listQuery: string = '';
  private listPages: number = 0;
  private readingMarks: Map<string, ReadingMark> = new Map();

  hasMoreThanOnePage(): boolean { return this.listPages > 1; }

  readingMark(): ReadingMark | undefined {
    return this.readingMarks.get(JSON.stringify([this.address(), this.id()]));
  }

  rememberReading(mark?: ReadingMark): void {
    if (!this.id()) return;
    const key = JSON.stringify([this.address(), this.id()]);
    this.readingMarks.delete(key);
    if (mark) this.readingMarks.set(key, mark);
    if (this.readingMarks.size > 64) this.readingMarks.delete(Array.from(this.readingMarks.keys())[0]);
  }

  // 到达底部且最新完成消息已在当前详情中才清除未读，不能用旧快照确认更新的轮次。
  readLatest(): void {
    if (!this.visible || this.page !== 'chat' || !this.detailReady || !this.turns.length || this.readingMark()) return;
    const id = this.id();
    const mark = obj(this.unread, id);
    const last = this.turns[this.turns.length - 1];
    if (!flag(mark, 'unread') || str(last, 'status') !== 'completed' || str(last, 'id') !== str(mark, 'turn')) return;
    const next = patch(this.unread, {});
    next[id] = patch(mark, { 'unread': false });
    this.saveMarks(next);
  }
  private expanding: Set<string> = new Set();
  private acceptedHints: Map<string, string> = new Map();
  quota: Row = {};
  quotaBusy: boolean = false;
  quotaError: string = '';
  // 同一身份下刷新失败时继续显示上次快照，界面明确标注不是最新结果。
  quotaStale: boolean = false;
  private quotaRevision: number = 0;
  projects: Row[] = [];
  threads: Row[] = [];
  selected: Row = {};
  turns: Row[] = [];
  requests: Row[] = [];
  pending: Row[] = [];
  unread: Row = {};
  theme: string = 'system';
  // 登录页和设置页把阅读请求交给入口页，避免在两个页面分别管理同意记录。
  privacyOpen: boolean = false;
  page: string = 'home';
  tab: number = 0;
  project: string = '';
  archived: boolean = false;
  search: string = '';
  searching: boolean = false;
  filter: number = 0;
  cursor: string = '';
  olderCursor: string = '';
  draft: string = '';
  attachments: Row[] = [];
  // 未采纳的桌面预测只存在内存。按钮按内容版本重建，同轮改写也不能复用旧手势。
  suggestion: Row = {};
  hintRevision: number = 0;
  // 断连、换号和过期会让在途快照失效。另记有效事件的到达顺序，即使重复的 SSE
  // 也应优先于在途详情，但无需重绘按钮或重置时钟。
  private hintEpoch: number = 0;
  private hintEvent: number = 0;
  activeRequest: Row = {};
  preview: Row = {};
  progress: string = '';
  notice: string = '';
  starting: boolean = true;
  busy: boolean = false;
  writing: boolean = false;
  live: boolean = false;
  visible: boolean = true;
  loading: boolean = false;
  historyLoading: boolean = false;
  detailReady: boolean = false;
  detailFailed: boolean = false;
  picking: boolean = false;
  private timeline: Timeline = new Timeline();
  private paged: boolean = false;
  private draftReady: boolean = false;
  private syncRevision: number = 0;
  private listRevision: number = 0;
  private streamRevision: number = 0;
  private listTimer: number = -1;
  private detailTimer: number = -1;
  private draftTimer: number = -1;
  private retry: number = -1;
  private noticeTimer: number = -1;
  private hintTimer: number = -1;
  private authRevision: number = 0;
  // 仅认证成功时推进。即使地址相同，换了凭据后也不能沿用旧表单。
  connectionVersion: number = 0;
  private refreshing: boolean = false;
  private refreshAgain: boolean = false;
  private renewing: boolean = false;
  private sessionToken: string = '';
  private probe?: Remote;
  private withdrawn: boolean = false;
  private deferredLogin?: Row;

  address(): string { return str(this.host, 'address'); }
  id(): string { return str(this.selected, 'id'); }
  connected(): boolean { return !!this.api && this.visible && this.live && flag(this.status, 'connected'); }
  currentOp(id: string): Row {
    return this.pending.find((r: Row) => str(r, 'threadId') === id) ?? {};
  }
  canWrite(): boolean {
    return this.connected() && this.detailReady && !this.writing && !this.picking &&
      !!this.id() && !str(this.currentOp(this.id()), 'id');
  }
  canCompose(): boolean {
    return this.canWrite() && capable(this.selected, 'send') &&
      (!str(this.selected, 'activeTurnId') || capable(this.selected, 'steer'));
  }
  plan(): string {
    return this.canCompose() && !str(this.selected, 'activeTurnId') && !this.requests.length &&
      str(obj(this.selected, 'settings'), 'mode') ? finalPlan(this.turns) : '';
  }
  question(): Row {
    if (this.requests.length) return this.requests[0];
    const active = str(this.selected, 'activeTurnId');
    const last = this.turns[this.turns.length - 1];
    if (!capable(this.selected, 'send') || !last || (active && active !== str(last,'id'))) return {};
    const explicit = replyQuestion(this.turns);
    if (str(explicit,'id') || active || str(last,'status') !== 'completed') return explicit;
    return suggestedQuestions(this.turns);
  }
  dotAllowed(): boolean {
    const dot = obj(this.status, 'dot');
    return this.connected() && flag(dot, 'enabled') && flag(dot, 'available');
  }
  projectName(id: string): string {
    return id && id !== '__none__' ? projectLabel(find(this.projects, id)) : '无项目';
  }
  threadLabel(thread: Row): string { return workspaceLabel(thread, this.projects); }
  unassigned(thread: Row): boolean {
    return !str(thread, 'projectId') && !str(projectFor(thread, this.projects), 'id');
  }
  indicator(row: Row): string {
    if (str(this.currentOp(str(row, 'id')), 'id')) return '结果待确认';
    return this.connected() ? phase(row) : '状态未知';
  }
  label(): string { return str(this.host, 'name') || str(this.status, 'hostName') || this.address(); }
  show(text: string): void {
    clearTimeout(this.noticeTimer);
    this.notice = text;
    this.noticeTimer = setTimeout(() => { this.notice = ''; }, 5500);
  }
  error(error: Error): void {
    this.show(error instanceof RemoteError ? error.message : '未能完成，请检查网络和本机存储后重试。');
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    if (this.withdrawn) return;
    this.files = new Attachments(context);
    try {
      await this.vault.open(context);
      this.theme = this.vault.setting('theme') || 'system';
      this.hosts = rows(await this.vault.read('device', 'hosts'), 'data');
      const last = find(this.hosts, this.vault.setting('last'));
      if (str(last, 'id')) await this.restoreHost(last);
    } catch (_) {
      this.show('无法读取本机设置或登录信息，请重新连接主机。');
    } finally {
      this.starting = !!this.deferredLogin;
    }
  }

  // 启动期间读取数据库或系统资产时用户可能切到后台。只保留待恢复的主机引用，
  // 不缓存刚取出的口令；下一次回到前台再取一次并走完整的身份检查。
  private async restoreHost(host: Row): Promise<void> {
    if (this.withdrawn) return;
    if (!this.visible) {
      this.deferredLogin = host;
      return;
    }
    this.deferredLogin = undefined;
    await this.switchHost(host);
    this.starting = !!this.deferredLogin;
  }

  setTheme(mode: string): void {
    this.theme = mode;
    this.vault.configure('theme', mode).catch(() => this.show('无法保存外观偏好'));
  }

  // 主机名只是本设备上的备注。按编号和规范地址同时核对，不能因为编辑了地址，
  // 就把另一台主机的记录或口令借过来。改名无需解密口令，也不重启当前的事件流。
  async renameHost(id: string, address: string, name: string): Promise<boolean> {
    if (this.busy || this.writing) return false;
    const saved = find(this.hosts, id);
    if (!id || !address || str(saved, 'address') !== address) {
      this.show('主机记录已变化，请重新选择。');
      return false;
    }
    const active = str(this.host, 'id') === id && this.address() === address;
    const label = name.trim() || (active ? str(this.status, 'hostName') : '') || address;
    if (label === str(saved, 'name')) return true;
    const updated = patch(saved, { 'name': label });
    const next = merge(this.hosts, [updated]);
    this.busy = true;
    // 若此前有切换主机操作正在等待读取凭据，不能让旧名称在改名后再次写回。
    this.authRevision++;
    try {
      await this.vault.write('device', 'hosts', { 'data': next });
      this.hosts = next;
      if (str(this.host, 'id') === id && this.address() === address) this.host = updated;
      this.show('主机名称已保存。');
      return true;
    } catch (_) {
      // 只有落盘成功才更新界面，失败时保留表单供用户重试。
      this.show('无法保存主机名称，请检查本机存储后重试。');
      return false;
    } finally {
      this.busy = false;
    }
  }

  async switchHost(host: Row): Promise<void> {
    if (this.withdrawn || this.busy || this.writing) return;
    const rev = this.authRevision;
    try {
      const token = await this.vault.token(host);
      if (rev !== this.authRevision) return;
      if (!this.visible) {
        if (this.starting) this.deferredLogin = host;
        return;
      }
      if (!token) throw new Error();
      await this.login(str(host, 'address'), token, str(host, 'name'));
    } catch (_) {
      this.show('请编辑主机，重新填写访问口令。');
    }
  }

  cancelLogin(): void {
    if (!this.busy || this.api) return;
    this.authRevision++;
    this.probe?.close();
    this.starting = false;
  }

  async login(input: string, password: string, name: string): Promise<void> {
    if (this.withdrawn || this.busy || this.writing || this.picking) return;
    this.busy = true;
    const rev = ++this.authRevision;
    let candidate: Remote | undefined = undefined;
    try {
      const data = parseConnection(input, password);
      const token = str(data, 'token');
      if (!token) throw new RemoteError('请输入访问口令或粘贴完整的连接链接。');
      const address = str(data, 'address');
      candidate = new Remote(address);
      this.probe = candidate;
      await candidate.json('/api/login', { 'password': token });
      if (rev !== this.authRevision) return;
      const status = await candidate.json('/api/status');
      const saved = this.hosts.find((row: Row) => str(row, 'address') === address) ?? {};
      const host: Row = { 'id': str(saved, 'id') || util.generateRandomUUID(), 'address': address,
        'name': name.trim() || str(saved, 'name') || str(status, 'hostName') || address };
      const pending = await this.vault.read(address, 'operations');
      const prefs = await this.vault.read(address, 'defaults');
      const marks = await this.vault.read(address, 'marks');
      if (rev !== this.authRevision) return;
      // 探测与登录成功后才切换，不能因输错口令断开正在工作的电脑。切换期间清空
      // 与主机绑定的界面状态，未提交的文字仍按地址和会话编号隔离在本地。
      // 从新建表单主动切换电脑时，切换成功后留在新建界面。表单按连接实例
      // 重新挂载，旧主机上的目录、模型和待填写名称不能转移到另一台电脑。
      const returnToNew = this.page === 'new' && !!this.api;
      this.disconnect();
      this.host = host;
      this.hosts = merge(this.hosts, [host]);
      this.api = candidate;
      this.connectionVersion++;
      this.sessionToken = token;
      this.status = status;
      this.pending = rows(pending, 'data');
      this.newSettings = settingsOf(prefs, true);
      if (returnToNew) this.page = 'new';
      this.unread = marks;
      this.notice = '';
      try {
        await this.vault.remember(host, token);
        await this.vault.write('device', 'hosts', { 'data': this.hosts });
        // 撤回同意可能与本机写入交错，不能让仍在收尾的旧登录重新开启自动连接。
        if (rev !== this.authRevision) return;
        await this.vault.configure('last', str(host, 'id'));
      } catch (_) {
        this.show('已连接，无法安全保留口令。下次启动请重新登录。');
      }
      if (candidate !== this.api) return;
      this.stream();
      this.refresh();
    } catch (e) {
      if (rev === this.authRevision) this.error(e as Error);
    } finally {
      if (candidate && candidate !== this.api) candidate.close();
      this.probe = undefined;
      this.busy = false;
    }
  }

  private disconnect(): void {
    this.leaveChat();
    this.stop();
    this.api?.close();
    this.api = undefined;
    this.sessionToken = '';
    this.host = {};
    this.status = {};
    this.projects = [];
    this.threads = [];
    this.pending = [];
    this.unread = {};
    this.options = {};
    this.newSettings = {};
    this.listQuery = '';
    this.listPages = 0;
    this.acceptedHints.clear();
    this.page = 'home';
    this.tab = 0;
    this.archived = false;
    this.project = '';
    this.search = '';
    this.searching = false;
    this.filter = 0;
    this.cursor = '';
    this.loading = false;
    this.renewing = false;
    this.listRevision++;
  }

  async logout(): Promise<void> {
    if (this.busy || this.writing) return;
    this.authRevision++;
    const old = this.api;
    this.api = undefined;
    this.disconnect();
    if (old) {
      old.stopEvents();
      old.clearDotPreview();
      old.json('/api/logout', {}).catch(() => {}).finally(() => old.close());
    }
    try {
      await this.vault.configure('last', '');
    } catch (_) { this.show('已断开，未能关闭自动登录。'); }
  }

  // 撤回后立即关闭当前订阅和未完成的登录，断开前不发送 /api/logout 等额外请求。
  // 不删除用户的口令、主机或草稿。磁盘写入失败交给入口页提示重试，重试也不恢复网络。
  async withdrawPrivacy(): Promise<void> {
    this.withdrawn = true;
    this.deferredLogin = undefined;
    this.visible = false;
    this.authRevision++;
    if (this.probe !== this.api) this.probe?.close();
    this.disconnect();
    await this.vault.configure('last', '');
  }

  async remove(host: Row): Promise<void> {
    if (this.busy || this.writing) return;
    try {
      if (str(host, 'id') === str(this.host, 'id')) await this.logout();
      await this.vault.forget(host);
      this.hosts = this.hosts.filter((r: Row) => str(r, 'id') !== str(host, 'id'));
      await this.vault.write('device', 'hosts', { 'data': this.hosts });
    } catch (_) { this.show('删除主机失败，请重试。'); }
  }

  // 401 仅重新建立身份和只读订阅，永不重放触发 401 的写入。普通掉线不删除 Token。
  private async renew(client: Remote): Promise<void> {
    if (this.renewing || this.api !== client || !this.visible) return;
    this.renewing = true;
    this.stop();
    try {
      await client.json('/api/login', { 'password': this.sessionToken });
      if (client !== this.api) return;
      this.stream();
      this.refresh();
    } catch (e) {
      if (client !== this.api) return;
      if (e instanceof RemoteError && e.status === 401) {
        const host = this.host;
        this.disconnect();
        this.vault.forget(host).catch(() => {});
        this.show('口令已失效，请重新连接。');
      } else this.retry = setTimeout(() => this.renew(client), 3500);
    } finally {
      if (client === this.api) this.renewing = false;
    }
  }

  foreground(value: boolean): void {
    if (this.withdrawn || this.visible === value) return;
    this.visible = value;
    if (!value) {
      this.flushDraft();
      this.stop();
      if (this.page === 'dot') this.page = 'home';
    } else if (this.api) {
      this.stream();
      this.refresh();
    } else if (this.deferredLogin) {
      this.restoreHost(this.deferredLogin);
    }
  }

  private stop(): void {
    this.streamRevision++;
    this.live = false;
    this.detailReady = false;
    this.clearHint();
    clearTimeout(this.retry);
    clearTimeout(this.listTimer);
    this.listTimer = -1;
    clearTimeout(this.detailTimer);
    this.detailTimer = -1;
    this.api?.stopEvents();
    this.clearQuota();
    // 只有同一主机、同一身份连续处于前台时才允许复用 Dot 快照。
    this.api?.clearDotPreview();
  }

  private stream(): void {
    const client = this.api;
    if (!client || !this.visible) return;
    this.stop();
    const revision = this.streamRevision;
    client.events((event: Row) => {
      if (revision !== this.streamRevision) return;
      const kind = str(event, 'kind');
      if (kind === 'status') {
        const was = this.connected();
        this.status = obj(event, 'data');
        this.live = true;
        if (this.connected() !== was) {
          this.syncRevision++;
          this.detailReady = false;
          if (!this.connected()) {
            this.clearHint();
            this.clearQuota();
          }
          if (this.connected()) {
            if (this.tab === 3) this.readQuota();
            this.schedule(true, true);
            // 先等待紧跟 status 的 resync，再合并拉取会话和列表。空项目列表也是
            // 有效结果，补读目录时不能再发一遍可能抢跑的会话详情请求。
            if (!this.projects.length || !Object.keys(this.options).length) this.catalog(client);
          }
        }
        if (!this.dotAllowed()) {
          client.clearDotPreview();
          if (this.page === 'dot') this.page = 'home';
        }
      } else if (kind === 'protocol') {
        const method = str(event, 'method');
        const params = obj(event, 'params');
        const current = !!this.id() && this.id() === str(params, 'threadId', str(obj(params, 'thread'), 'id'));
        if (current) {
          if (method === 'turn/started' || method === 'thread/archived' || method === 'thread/closed') {
            this.clearHint();
          }
          this.timeline.apply(method, params);
          this.turns = this.timeline.turns;
          this.selected = this.timeline.thread;
        }
        if (method.startsWith('turn/') || method.startsWith('thread/') || method === 'item/completed') {
          this.schedule(true, current && (method === 'turn/completed' || method === 'thread/name/updated'));
        }
      } else if (kind === 'resync' || kind === 'request' || kind === 'request-resolved') {
        if (kind === 'resync') this.clearHint();
        this.syncRevision++;
        this.detailReady = false;
        this.schedule(true, true);
      } else if (kind === 'prompt-suggestion') {
        if (this.connected()) this.hint(event, true);
      } else if (kind === 'codex-info-invalidated' && flag(event, 'clear')) {
        // 普通用量通知可能随每次生成连续到达。它不包含完整读数，不应清空
        // 卡片或触发轮询。只有主机明确报告账户变化时，才立即隔离旧身份。
        this.clearHint();
        this.acceptedHints.clear();
        client.clearDotPreview();
        if (this.page === 'dot') this.page = 'home';
        this.clearQuota();
        if (this.tab === 3) this.readQuota();
      }
    }, (error: Error) => {
      if (revision !== this.streamRevision) return;
      this.stop();
      if (this.page === 'dot') this.page = 'home';
      if (error instanceof RemoteError && error.status === 401) {
        this.renew(client);
      } else {
        this.retry = setTimeout(() => this.stream(), 3000);
      }
    });
  }

  private clearHint(): void {
    // 即使还没收到建议，换号或断线之前发出的详情也不能再填回旧账号的预测。
    this.hintEpoch++;
    clearTimeout(this.hintTimer);
    this.hintTimer = -1;
    if (str(this.suggestion, 'sourceTurnId')) {
      this.suggestion = {};
      this.hintRevision++;
    }
  }

  private latestTurnId(): string {
    const last = this.turns[this.turns.length - 1];
    return str(this.selected, 'activeTurnId') || (last ? str(last, 'id') : '');
  }

  private validHintText(text: string): boolean {
    // 先检查 UTF-16 长度，避免为异常大的消息分配缓冲区，再按主机的 UTF-8 字节上限检查。
    if (text.length > 8192 || !text.trim()) return false;
    try {
      return new util.TextEncoder().encodeInto(text).length <= 8192;
    } catch (_) {
      // 预测是可选信息。编码失败不能让整页详情失败或中断后续 SSE。
      return false;
    }
  }

  private hint(row: Row, live: boolean): void {
    const thread = row['threadId'];
    const source = row['sourceTurnId'];
    const text = row['text'];
    const latest = this.latestTurnId();
    // 首次读取历史时实时事件可能抢先到达。先暂存，等详情确认最后一轮已完成后才展示。
    // 事件流包含其他会话，旧轮次和异常事件只应忽略。详情缺字段则表示主机没有有效建议。
    // 输入来自网络，不使用会把数字转成字符串的 str()，长度与 Rust 主机统一按 UTF-8 字节算。
    if (typeof thread !== 'string' || !thread || thread !== this.id() ||
      typeof source !== 'string' || !source || (source !== latest && !(live && this.refreshing && !latest)) ||
      this.acceptedHints.get(thread) === source || typeof text !== 'string' || !this.validHintText(text)) {
      if (!live) this.clearHint();
      return;
    }
    if (live) this.hintEvent++;
    if (this.suggestion['threadId'] === thread && this.suggestion['sourceTurnId'] === source &&
      this.suggestion['text'] === text) return;
    clearTimeout(this.hintTimer);
    this.suggestion = { 'threadId': thread, 'sourceTurnId': source, 'text': text };
    const revision = ++this.hintRevision;
    // 与主机的十分钟缓存保持一致。相同内容的快照不会无限续期，过期回调不能清空下一条。
    this.hintTimer = setTimeout(() => {
      if (this.hintRevision === revision) this.clearHint();
    }, 10 * 60 * 1000);
  }

  suggestionText(): string {
    const last = this.turns[this.turns.length - 1];
    if (!last || this.suggestion['threadId'] !== this.id() || this.suggestion['sourceTurnId'] !== str(last, 'id') ||
      str(last, 'status') !== 'completed' || !this.canCompose() || this.draft || this.attachments.length ||
      str(this.selected, 'activeTurnId') || this.requests.length) return '';
    // 桌面会先通知会话活跃，稍后才给出新的 activeTurnId。间隙内也不显示上一轮的预测。
    const status = str(this.selected, 'status', str(obj(this.selected, 'status'), 'type'));
    if (status === 'active' || status === 'inProgress' || str(this.question(), 'id')) return '';
    return str(this.suggestion, 'text');
  }

  acceptHint(expected: Row): boolean {
    // 松手时重新核对。手势期间被替换的建议、哪怕只有空格的草稿都不能被覆盖。
    if (expected !== this.suggestion) return false;
    const text = this.suggestionText();
    if (!text) return false;
    const id = this.id();
    this.acceptedHints.delete(id);
    this.acceptedHints.set(id, str(expected, 'sourceTurnId'));
    if (this.acceptedHints.size > 128) this.acceptedHints.delete(this.acceptedHints.keys().next().value);
    this.clearHint();
    // 唯一写入是普通可编辑草稿。采纳不提交请求，也不触发一次新的预测。
    this.changeText(text);
    return true;
  }

  // 事件风暴期间只合并刷新通知，文本 delta 在收到时直接应用，不为每个字符发起 RPC。
  private schedule(list: boolean, detail: boolean): void {
    if (list && this.listTimer === -1) this.listTimer = setTimeout(() => {
      this.listTimer = -1;
      if (this.visible) this.loadThreads();
    }, 500);
    if (detail && this.id() && this.detailTimer === -1) this.detailTimer = setTimeout(() => {
      this.detailTimer = -1;
      this.detail();
    }, 180);
  }

  async refresh(): Promise<void> {
    const client = this.api;
    if (!client || !this.visible) return;
    this.loadThreads();
    if (this.id()) this.detail();
    await this.catalog(client);
  }

  private async catalog(client: Remote): Promise<void> {
    try {
      const result = await client.json('/api/projects');
      if (client === this.api) this.projects = rows(result, 'data');
    } catch (e) {
      if (client === this.api && e instanceof RemoteError && e.status === 401) this.renew(client);
    }
    if (client !== this.api) return;
    try {
      const result = await client.json('/api/session-options');
      if (client === this.api) this.options = result;
    } catch (_) { /* 旧主机没有偏好目录时保留主机默认设置。 */ }
  }

  // 只有实际切换到设置页才自动读取。重按当前标签、展开明细和关闭面板都
  // 复用同一份数据，避免把布局变化或用户浏览明细误认为又一次刷新。
  switchTab(tab: number): void {
    if (this.tab === tab) return;
    this.tab = tab;
    if (tab === 3) this.readQuota();
  }

  // 归档列表内也可以搜索，返回键按进入顺序逐级退出，不能一下跳回普通列表。
  exitInboxMode(): void {
    if (this.searching || this.search) {
      this.searching = false;
      this.search = '';
    } else if (this.archived) {
      this.archived = false;
    } else return;
    this.loadThreads();
  }

  // 同一主机的 Codex 账户也可能发生切换。旧读取即使最后成功，也不能回填到
  // 当前设置页。断线和切入后台时同步撤销在途任务，额度仅保存在内存中。
  private clearQuota(): void {
    this.quotaRevision++;
    this.quota = {};
    this.quotaBusy = false;
    this.quotaError = '';
    this.quotaStale = false;
  }

  async readQuota(): Promise<void> {
    const client = this.api;
    if (!client || !this.connected() || this.quotaBusy) return;
    const revision = ++this.quotaRevision;
    this.quotaBusy = true;
    try {
      const data = await this.quotaSnapshot(client, revision);
      if (!data) return;
      if (client !== this.api || revision !== this.quotaRevision) return;
      // 请求期间沿用上次数据；成功后整份替换，避免进度、重置时间和套餐错位。
      this.quota = data;
      this.quotaStale = false;
      this.quotaError = '';
    } catch (e) {
      if (client !== this.api || revision !== this.quotaRevision) return;
      // 上游身份切换与 SSE 通知可能乱序。身份无法确认时不可沿用旧账户的数据。
      if (e instanceof RemoteError && e.code === 'CODEX_INFO_CHANGED') {
        this.clearQuota();
        this.quotaError = '暂时无法同步额度，请稍后重试。';
        return;
      }
      this.quotaStale = Object.keys(this.quota).length > 0;
      this.quotaError = this.quotaStale ? '刷新失败，以下为上次读取的额度。' :
        (e instanceof RemoteError && e.status === 404 ? '请更新主机程序以查看额度。' : '暂时无法读取额度。');
      if (e instanceof RemoteError && e.status === 401) this.renew(client);
    } finally {
      if (revision === this.quotaRevision) this.quotaBusy = false;
    }
  }

  private async quotaSnapshot(client: Remote, revision: number): Promise<Row | undefined> {
    // 主机在读取期间收到用量推送也会返回 CODEX_INFO_CHANGED。它表明这次
    // 快照不可用，未必换了账户。与普通通知分开处理，短暂等待后补读最多两次；
    // 成功即结束，不订阅用量变化进行轮询，也不对网络、权限或其他错误重试。
    const delays = [180, 520];
    for (let attempt = 0; ; attempt++) {
      try {
        return await client.json('/api/codex-info');
      } catch (e) {
        if (!(e instanceof RemoteError) || e.code !== 'CODEX_INFO_CHANGED' ||
          attempt >= delays.length || this.tab !== 3) throw e as Error;
        if (client !== this.api || revision !== this.quotaRevision || !this.connected()) return undefined;
        // 保持一次刷新的忙碌状态。真正的账户切换、退出和断线由 clearQuota()
        // 立即隔离，延时结束后再次验证身份，旧请求不能向新账户补发。
        await new Promise<void>((resolve: () => void) => { setTimeout(resolve, delays[attempt]); });
        if (client !== this.api || revision !== this.quotaRevision || !this.connected() || this.tab !== 3) {
          return undefined;
        }
      }
    }
  }

  async loadThreads(more: boolean = false): Promise<void> {
    const client = this.api;
    if (!client || (more && (!this.cursor || this.loading))) return;
    const revision = ++this.listRevision;
    let url = '/api/threads?activity=1';
    if (this.archived) url += '&archived=true';
    if (this.search.trim()) url += '&search=' + encodeURIComponent(this.search.trim());
    if (this.project && this.project !== '__none__') url += '&projectId=' + encodeURIComponent(this.project);
    // SSE 会不断刷新首屏。相同筛选下保留已翻出的历史，避免读者被推回顶部。
    // 筛选改变则清空旧快照，不能让上一个项目的游标或归档状态进入新的查询。
    const query = url + '|' + this.project;
    if (this.listQuery !== query) {
      this.listPages = 0;
      this.listQuery = query;
      this.cursor = '';
      this.threads = [];
    }
    const append = more && !!this.cursor;
    if (append) url += '&cursor=' + encodeURIComponent(this.cursor);
    this.loading = true;
    try {
      const result = await client.json(url);
      if (revision !== this.listRevision) return;
      const incoming = rows(result, 'data');
      if (!append && this.listPages > 1 && str(result,'nextCursor')) {
        const received = new Set<string>(incoming.map((r: Row) => str(r,'id')));
        this.threads = incoming.concat(this.threads.filter((r: Row) => !received.has(str(r,'id'))));
      } else {
        this.threads = merge(append ? this.threads : [], incoming);
        this.cursor = str(result, 'nextCursor');
        this.listPages = append ? this.listPages + 1 : 1;
      }
      const next = patch(this.unread, {});
      let changed = false;
      for (const thread of incoming) {
        const last = obj(obj(thread,'activity'), 'lastTurn');
        const id = str(thread,'id');
        if (str(last, 'status') !== 'completed' || str(obj(next,id),'turn') === str(last,'id')) continue;
        next[id] = { 'turn': str(last, 'id'), 'unread': !!next[id] &&
          (this.id() !== id || this.page !== 'chat' || !!this.readingMark()) } as Row;
        changed = true;
      }
      if (changed) this.saveMarks(next);
    } catch (e) {
      if (revision !== this.listRevision) return;
      if (e instanceof RemoteError && e.status === 401) this.renew(client);
      else if (this.connected()) this.error(e as Error);
    } finally {
      if (revision === this.listRevision) this.loading = false;
    }
  }

  private saveMarks(marks: Row): void {
    this.unread = marks;
    this.vault.write(this.address(), 'marks', marks).catch(() => this.show('已读状态无法保存。'));
  }


  async openChat(row: Row): Promise<void> {
    if (this.writing || this.picking) return;
    this.leaveChat();
    const timeline = this.timeline;
    timeline.thread = row;
    this.selected = row;
    this.page = 'chat';
    const id = this.id();
    try {
      const draft = await this.vault.read(this.address(), 'draft/' + id);
      if (timeline !== this.timeline) return;
      this.draft = str(draft, 'text');
      this.attachments = rows(draft,'files');
    } catch (_) {
      if (timeline === this.timeline) this.show('无法恢复此会话的草稿。');
    }
    if (timeline === this.timeline) {
      this.draftReady = true;
      this.detail();
    }
  }

  leaveChat(): void {
    this.flushDraft();
    this.draftReady = false;
    this.files?.cancel();
    clearTimeout(this.detailTimer);
    this.detailTimer = -1;
    this.timeline = new Timeline();
    this.expanding = new Set<string>();
    this.detailReady = false;
    this.detailFailed = false;
    this.refreshAgain = false;
    this.refreshing = false;
    this.historyLoading = false;
    this.paged = false;
    this.olderCursor = '';
    this.selected = {};
    this.preview = {};
    this.turns = [];
    this.requests = [];
    this.activeRequest = {};
    this.clearHint();
    this.attachments = [];
    this.draft = '';
    this.page = 'home';
  }

  async detail(): Promise<void> {
    const client = this.api;
    const timeline = this.timeline;
    if (!client || !this.id() || !this.visible || !this.draftReady) return;
    if (this.refreshing) {
      this.refreshAgain = true;
      return;
    }
    this.refreshing = true;
    const revision = timeline.revision;
    const epoch = this.streamRevision;
    const sync = this.syncRevision;
    const hintEpoch = this.hintEpoch;
    const hintEvent = this.hintEvent;
    try {
      const result = await client.json('/api/threads/' + encodeURIComponent(this.id()) + '?view=timeline');
      if (timeline !== this.timeline || epoch !== this.streamRevision) return;
      if (str(obj(result, 'thread'),'id') !== this.id()) throw new RemoteError('会话编号不一致，请重新加载。');
      timeline.sync(result, revision, this.paged);
      this.selected = timeline.thread;
      this.turns = timeline.turns;
      if (!this.paged) this.olderCursor = str(result, 'nextCursor');
      this.requests = rows(result,'requests').filter((r: Row) => str(r,'status') !== 'resolved');
      // 建议与历史分开校验，避免等待期间的实时建议导致整页历史丢失。首屏暂存的 SSE
      // 若属于旧轮次，则以详情核实后的最新轮次为准，不能挤掉当前轮的有效建议。
      const source = str(this.suggestion, 'sourceTurnId');
      if (this.connected() && hintEpoch === this.hintEpoch &&
        (hintEvent === this.hintEvent || (source && source !== this.latestTurnId()))) {
        this.hint(obj(result, 'promptSuggestion'), false);
      }
      this.detailReady = !this.refreshAgain && this.syncRevision === sync;
      // 同高度的详情更新不会触发布局回调。仅在跟随末尾时同步已读状态。
      this.readLatest();
      this.detailFailed = false;
      if ((this.page === 'request' || this.page === 'request-details') && !this.sameRequest(this.activeRequest)) {
        this.page = 'chat';
        this.activeRequest = {};
        this.show('问题已更新，请核对当前会话。');
      }
    } catch (e) {
      if (timeline !== this.timeline || epoch !== this.streamRevision) return;
      this.detailFailed = true;
      this.detailReady = false;
      if (e instanceof RemoteError && e.status === 401) this.renew(client);
      else this.error(e as Error);
    } finally {
      if (timeline === this.timeline) {
        this.refreshing = false;
        if (this.refreshAgain || epoch !== this.streamRevision) {
          this.refreshAgain = false;
          this.schedule(false, true);
        }
      }
    }
  }

  async older(): Promise<void> {
    const client = this.api;
    const timeline = this.timeline;
    const cursor = this.olderCursor;
    if (!cursor || !client || this.historyLoading) return;
    this.historyLoading = true;
    try {
      const result = await client.json('/api/threads/' + encodeURIComponent(this.id()) + '/turns?view=timeline&cursor=' + encodeURIComponent(cursor));
      if (timeline !== this.timeline || cursor !== this.olderCursor) return;
      this.paged = true;
      this.olderCursor = str(result,'nextCursor');
      timeline.turns = merge(rows(result,'data'), this.turns);
      this.turns = timeline.turns;
    } catch (e) {
      if (timeline === this.timeline) this.error(e as Error);
    } finally { if (timeline === this.timeline) this.historyLoading = false; }
  }

  async expand(turn: Row, item?: Row): Promise<void> {
    const client = this.api;
    if (!client) return;
    const timeline = this.timeline;
    const tid = str(turn, 'id');
    const source = find(timeline.turns, tid);
    if (!str(source, 'id') || !this.connected()) return;
    const cursor = str(source, 'historyCursor');
    const group = this.expanding;
    const key = JSON.stringify([tid, item ? str(item, 'id') : '']);
    if (group.has(key)) return;
    if (item && find(rows(source, 'items'), str(item,'id'))['detailsDeferred'] === false) return;
    if (!item && source['historyMore'] === false) return;
    let path = '/api/threads/' + encodeURIComponent(this.id()) + '/turns/' + encodeURIComponent(tid) + '/items';
    if (item) {
      path += '/' + encodeURIComponent(str(item, 'id'));
      if (Object.keys(item).includes('detailBeforeId')) path += '?before=' + encodeURIComponent(str(item, 'detailBeforeId'));
    } else if (cursor) path += '?cursor=' + encodeURIComponent(cursor);
    group.add(key);
    if (!item) {
      timeline.turns = merge(timeline.turns, [patch(source, { 'historyLoading': true })]);
      this.turns = timeline.turns;
    }
    try {
      const result = await client.json(path);
      if (timeline !== this.timeline) return;
      const current = find(timeline.turns, tid);
      if (!str(current, 'id')) return;
      const extra: Row = {};
      const content = rows(current, 'items');
      if (item) {
        const full = obj(result, 'item');
        const existing = find(content, str(item,'id'));
        if (!str(existing, 'id')) return;
        if (str(full, 'id') !== str(item, 'id') || str(full, 'type') !== str(existing, 'type')) {
          throw new RemoteError('返回的记录与所选工具不一致。');
        }
        extra['items'] = merge(content, [patch(patch(existing, full), { 'detailsDeferred': false })]);
      } else {
        extra['items'] = merge(content, rows(result, 'data'));
        extra['historyCursor'] = str(result, 'nextCursor');
        extra['historyMore'] = !!str(result, 'nextCursor');
      }
      timeline.turns = merge(timeline.turns, [patch(current, extra)]);
      this.turns = timeline.turns;
    } catch (e) { if (timeline === this.timeline) this.error(e as Error); }
    finally {
      group.delete(key);
      if (!item && timeline === this.timeline) {
        const current = find(timeline.turns, tid);
        if (str(current, 'id')) {
          timeline.turns = merge(timeline.turns, [patch(current, { 'historyLoading': false })]);
          this.turns = timeline.turns;
        }
      }
    }
  }

  changeText(value: string): void {
    this.draft = value;
    clearTimeout(this.draftTimer);
    this.draftTimer = setTimeout(() => this.flushDraft(), 240);
  }

  private flushDraft(): void {
    clearTimeout(this.draftTimer);
    if (!this.id() || !this.draftReady) return;
    this.vault.write(this.address(), 'draft/' + this.id(), { 'text': this.draft, 'files': this.attachments })
      .catch(() => this.show('草稿未能保存到设备。'));
  }

  async pick(images: boolean): Promise<void> {
    if (!this.canCompose() || !this.files || this.attachments.length >= 8) return;
    const current = this.timeline;
    this.picking = true;
    try {
      const files = await this.files.pick(images, 8 - this.attachments.length);
      if (current !== this.timeline) {
        await this.files.release(files);
        return;
      }
      this.attachments = this.attachments.concat(files);
      this.flushDraft();
    } catch (e) { this.error(e as Error); }
    finally { this.picking = false; }
  }

  removeFile(file: Row): void {
    if (this.writing || this.picking || str(this.currentOp(this.id()), 'id')) return;
    this.attachments = this.attachments.filter((f: Row) => str(f, 'id') !== str(file, 'id'));
    this.flushDraft();
    this.files?.release([file]).catch(() => {});
  }

  // 记录只保存核对所需的 ID 和动作类型，不保存审批回答、口令或私密输入。
  // 失败分为明确拒绝和结果未知两类。后者必须由用户查询原记录，禁止后台补发。
  private async write(path: string, body: Row, kind: string, id: string): Promise<Row | undefined> {
    const client = this.api;
    if (!client || !this.connected() || this.writing || str(this.currentOp(id), 'id')) return undefined;
    let operation: string;
    try {
      operation = util.generateRandomUUID().replace(new RegExp('-', 'g'), '');
    } catch (_) {
      this.show('无法建立操作编号，本次操作未发送。');
      return undefined;
    }
    const op: Row = { 'id': operation, 'threadId': id, 'kind': kind };
    this.writing = true;
    const epoch = this.streamRevision;
    const version = this.syncRevision;
    const original = this.timeline;
    const turn = str(this.selected, 'activeTurnId');
    const request = this.activeRequest;
    this.pending = this.pending.concat([op]);
    let submitted = false;
    try {
      await this.vault.write(client.address, 'operations', { 'data': this.pending });
      if (client !== this.api || epoch !== this.streamRevision || !this.connected()) {
        throw new RemoteError('连接已中断，未提交。');
      }
      // 持久化期间仍可收到已处理通知或切换页面。写入前的最后一次核对拦住过期审批，
      // 也避免把离开上一会话前点击的动作应用到新会话。
      if (id !== '__new__' && (original !== this.timeline || id !== this.id() || !this.detailReady ||
        version !== this.syncRevision || turn !== str(this.selected, 'activeTurnId') ||
        ((kind === 'response' || kind === 'answer') && !this.sameRequest(request)) ||
        (kind === 'execute-plan' && finalPlan(this.turns) !== str(body, 'planItemId')))) {
        throw new RemoteError('会话状态已变化，本次未提交，请重新核对。');
      }
      submitted = true;
      const result = await client.json(path, patch(body, { 'operationId': operation }));
      if (client !== this.api) return undefined;
      if (['unknown','pending'].includes(str(result,'status'))) {
        this.show('操作结果待确认，请查询后再继续。');
        return undefined;
      }
      await this.settled(operation, kind, id);
      return result;
    } catch (e) {
      if (client !== this.api) return undefined;
      const definite = e instanceof RemoteError && e.status >= 400 && e.status < 500 &&
        !['operation_unknown','RESULT_UNKNOWN'].includes(e.code);
      if (!submitted || definite) {
        this.pending = this.pending.filter((r: Row) => str(r, 'id') !== operation);
        this.vault.write(client.address, 'operations', { 'data': this.pending }).catch(() => {});
        this.error(e as Error);
      } else this.show('尚未收到操作回执，请查询结果，避免重复提交。');
      if (e instanceof RemoteError && e.status === 401) this.renew(client);
      return undefined;
    } finally { this.writing = false; }
  }

  private async settled(operation: string, kind: string, id: string): Promise<void> {
    const scope = this.address();
    if (kind === 'send') {
      const draft = await this.vault.read(scope, 'draft/' + id);
      await this.vault.write(scope, 'draft/' + id, { 'text': '', 'files': [] });
      if (scope === this.address() && id === this.id()) {
        this.draft = '';
        this.attachments = [];
      }
      this.files?.release(rows(draft,'files')).catch(() => {});
    }
    if (scope !== this.address()) return;
    const remaining = this.pending.filter((r: Row) => str(r,'id') !== operation);
    await this.vault.write(scope, 'operations', { 'data': remaining });
    if (scope === this.address()) this.pending = remaining;
  }

  async check(op: Row, forget: boolean = false): Promise<void> {
    const client = this.api;
    if (!client || this.writing || !str(op, 'id')) return;
    const stored = this.currentOp(str(op,'threadId'));
    if (str(stored,'id') !== str(op,'id')) return;
    this.writing = true;
    try {
      const id = str(op,'id');
      const kind = str(op,'kind');
      const data: Row = forget ? { 'status': 'rejected' } : await client.json('/api/operations/' + id);
      if (client !== this.api) return;
      const status = str(data,'status');
      const ok = ['accepted','completed','succeeded','success'].includes(status);
      if (!ok && !['failed','rejected'].includes(status)) {
        this.show('操作还没有明确结果，请核对会话后再查询。');
        return;
      }
      if (this.id() === str(op,'threadId')) {
        this.syncRevision++;
        this.detailReady = false;
      }
      await this.settled(id, ok ? kind : '', str(op,'threadId'));
      this.show(forget ? '已移除本地记录，未重新提交。' : ok ? '主机已接受此操作。' : '主机未执行此操作。');
      this.refresh();
      if (ok && kind === 'create') {
        this.writing = false;
        const created = obj(obj(data,'result'),'thread');
        if (str(created,'id')) await this.openChat(created);
      }
    } catch (e) { if (client === this.api) this.error(e as Error); }
    finally { this.writing = false; }
  }

  async send(answer: string = ''): Promise<void> {
    const client = this.api;
    const id = this.id();
    const tid = str(this.selected,'activeTurnId');
    if (!client || !this.canCompose()) return;
    const text = answer || this.draft;
    const files: Row[] = answer ? [] : this.attachments;
    if (!text.trim() && !files.length) return;
    this.flushDraft();
    const body: Row = { 'text': text, 'expectedControlTarget': 'shared' };
    if (tid) body['expectedTurnId'] = tid;
    if (files.length && this.files) {
      this.picking = true;
      this.progress = '准备上传…';
      try {
        body['attachments'] = await this.files.upload(client, id, files, (label: string) => { this.progress = label; });
      } catch (e) {
        if (client === this.api) this.error(e as Error);
        return;
      } finally { this.picking = false; this.progress = ''; }
    }
    if (client !== this.api || this.id() !== id || str(this.selected, 'activeTurnId') !== tid || !this.canCompose()) {
      this.show('会话已变化，请重新核对后发送。');
      return;
    }
    const timeline = this.timeline;
    const previousHint = this.suggestion;
    const result = await this.write('/api/threads/' + encodeURIComponent(id) + '/send', body, answer ? 'answer' : 'send', id);
    if (result && timeline === this.timeline && this.id() === id) {
      // 短任务的完成事件和新建议可能早于发送回执。只撤销发送时那一条预览。
      if (previousHint === this.suggestion) this.clearHint();
      // SSE 和 HTTP 没有到达顺序保证。短任务可能在回执到达前就已执行完成，
      // 此时不能再把状态切回执行中，也不能覆盖桌面随后启动的另一轮。
      const acceptedTurn = str(result, 'turnId');
      const observed = find(this.turns, acceptedTurn);
      if (acceptedTurn && !str(observed, 'id') && str(this.selected, 'activeTurnId') === tid) {
        this.timeline.thread = patch(this.selected, { 'activeTurnId': acceptedTurn, 'status': 'active' });
        this.selected = this.timeline.thread;
      }
      if (answer) this.page = 'chat';
    }
    this.schedule(true, true);
  }

  async command(action: string, value: Row): Promise<void> {
    if (!this.canWrite() || !['interrupt', 'execute-plan', 'settings'].includes(action)) return;
    const id = this.id();
    if (action === 'interrupt' && (!capable(this.selected, 'interrupt') || !str(value,'turnId') ||
      str(value,'turnId') !== str(this.selected, 'activeTurnId'))) return;
    if (action === 'execute-plan' && (!this.plan() || this.plan() !== str(value,'planItemId') ||
      str(this.turns[this.turns.length - 1], 'id') !== str(value,'sourceTurnId'))) return;
    if (action === 'settings' && !capable(this.selected, 'send')) return;
    const result = await this.write('/api/threads/' + encodeURIComponent(id) + '/' + action, value, action, id);
    if (result && this.id() === id) {
      if (action === 'settings') {
        // 主机可能根据受管策略拒绝某种审核方式。仅比较实际回执，不能把本地
        // 选择写作已生效的值，后续仍通过会话刷新取得最新设置。
        const changes = settingsOf(obj(value, 'settings'), false);
        const actual = settingsOf(obj(result, 'settings'), false);
        const requested = str(changes, 'approvalsReviewer');
        const effective = str(actual, 'approvalsReviewer');
        if (typeof changes['fastMode'] === 'boolean' && changes['fastMode'] !== actual['fastMode']) {
          this.show('主机未确认所选的 Fast 模式，请查看会话设置。');
        } else if (requested && effective && requested !== effective) {
          this.show('主机限制了审核方式，当前仍使用「' + reviewerLabel(effective) + '」。');
        } else if (str(this.selected, 'activeTurnId')) {
          this.show('设置从下一轮生效，当前审批保持原设置。');
        }
      }
      this.page = 'chat';
      this.detailReady = false;
    }
    this.schedule(true, true);
  }

  private matchingRequest(request: Row): Row {
    // 列表可能同时出现多条审批，重排不影响已经打开的请求。异步问题不在
    // requests 中，仅当会话中没有待处理的主机请求时才允许回退到推测问题。
    return this.requests.length ? find(this.requests, str(request, 'id')) : this.question();
  }

  sameRequest(request: Row): boolean {
    const current = this.matchingRequest(request);
    return !!str(current, 'id') && str(current, 'id') === str(request, 'id') &&
      str(current, 'threadId') === str(request, 'threadId') && str(current, 'turnId') === str(request, 'turnId') &&
      str(current, 'delivery') === str(request, 'delivery') && str(current, 'status') === str(request, 'status') &&
      str(current, 'method') === str(request, 'method') &&
      flag(current, 'suggested') === flag(request, 'suggested') &&
      JSON.stringify(current['params']) === JSON.stringify(request['params']) &&
      JSON.stringify(current['questions']) === JSON.stringify(request['questions']);
  }

  mayRespond(): boolean {
    const current = this.matchingRequest(this.activeRequest);
    if (!this.canWrite() || !this.sameRequest(this.activeRequest)) return false;
    if (str(current,'delivery') === 'async') return this.canCompose();
    return capable(this.selected,'approvals') && str(current,'threadId') === this.id() &&
      str(current, 'status') === 'pending';
  }

  async answer(response: Row): Promise<void> {
    if (!this.mayRespond()) return;
    const request = this.matchingRequest(this.activeRequest);
    if (str(request, 'delivery') === 'async') {
      await this.send(str(response, 'text'));
      return;
    }
    const result = await this.write('/api/requests/' + encodeURIComponent(str(request,'id')) +
      '/respond', { 'response': response }, 'response', this.id());
    if (result) {
      this.detailReady = false;
      this.page = 'chat';
    }
    this.schedule(true, true);
  }

  async create(project: string, settings: Row): Promise<void> {
    const body: Row = { 'settings': settingsOf(settings, true) };
    if (project) body['projectId'] = project;
    const data = await this.write('/api/threads', body, 'create', '__new__');
    if (!data) return;
    this.newSettings = settingsOf(settings, true);
    this.vault.write(this.address(), 'defaults', this.newSettings).catch(() => this.show('新建成功，未能保存偏好。'));
    this.archived = false;
    this.search = '';
    this.searching = false;
    this.tab = 0;
    this.filter = 0;
    this.project = project;
    this.loadThreads();
    if (str(obj(data,'thread'),'id')) await this.openChat(obj(data,'thread'));
  }

  // 选择目录只是表单操作。只有用户确认“添加项目并开始”才登记，返回主机确认的
  // ID 给表单，不提前改变首页的筛选。第二步创建失败后重试可直接复用该 ID。
  async register(name: string, path: string): Promise<string> {
    if (!this.connected() || this.writing || !flag(this.options, 'projectCreation') ||
      !name.trim() || !path || str(this.currentOp('__new__'), 'id')) return '';
    const known = projectAt(path, this.projects, false);
    if (str(known, 'id')) return str(known, 'id');
    const result = await this.write('/api/projects', { 'name': name, 'path': path }, 'create-project', '__new__');
    if (!result) return '';
    const project = obj(result, 'project');
    if (!str(project,'id')) {
      this.show('未取得项目编号，请检查主机上的项目列表。');
      this.refresh();
      return '';
    }
    this.projects = merge(this.projects, [project]);
    return str(project, 'id');
  }

  async repair(recovery: Row): Promise<void> {
    const client = this.api;
    const action = str(recovery,'action');
    const ticket = str(recovery,'ticket');
    const current = obj(this.status,'recovery');
    if (!client || !this.live || this.connected() || this.busy || !ticket || !['start', 'restart'].includes(action) ||
      str(current,'ticket') !== ticket || str(current,'phase') !== 'available' || str(current,'action') !== action) return;
    this.busy = true;
    try {
      await client.json('/api/recovery', { 'action': action, 'ticket': ticket, 'confirmRestart': action === 'restart' });
    } catch (_) { this.show('未收到修复回执，请查看主机状态。'); }
    finally {
      this.busy = false;
      if (client === this.api) this.stream();
    }
  }
}
