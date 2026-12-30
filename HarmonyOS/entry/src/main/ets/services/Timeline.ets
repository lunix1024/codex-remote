import { Row, str, num, flag, obj, rows } from '../network/Protocol';

// 所有事件都创建新对象，不原地修改 ArkUI 正在显示的嵌套数组。相同编号的项保持
// 第一次出现的位置，内容采用最后一个版本，防止先收到流事件再收到快照时出现两份。
export function patch(base: Row, update: Row): Row {
  const result: Row = {};
  for (const key of Object.keys(base)) result[key] = base[key];
  for (const key of Object.keys(update)) result[key] = update[key];
  return result;
}

export function merge(old: Row[], fresh: Row[]): Row[] {
  const result = new Map<string, Row>();
  for (const entry of old.concat(fresh)) {
    const id = str(entry, 'id');
    if (id) result.set(id, entry);
  }
  return Array.from(result.values());
}

export function find(list: Row[], id: string): Row {
  return list.find((r: Row) => str(r, 'id') === id) ?? {};
}

export function phase(thread: Row): string {
  const activity = obj(thread, 'activity');
  const pending = rows(activity, 'pendingRequests');
  if (pending.some((r: Row) => str(r,'kind') === 'approval')) return '待审批';
  if (pending.some((r: Row) => str(r,'kind') === 'input')) return '待补充信息';
  if (pending.length > 0) return '需要处理';
  const last = obj(activity, 'lastTurn');
  const status = str(thread, 'status', str(obj(thread, 'status'), 'type'));
  if (str(last, 'asyncQuestionId')) return '待回复';
  if (str(thread, 'activeTurnId') || status === 'active' || status === 'inProgress') return '执行中';
  if (['failed', 'systemError'].includes(status) || str(last, 'status') === 'failed') return '执行失败';
  const end = str(last, 'status', status);
  if (end === 'completed') return '已完成';
  if (end === 'interrupted') return '已停止';
  if (end === 'inProgress') return '执行中';
  return status === 'idle' ? '就绪' : '未运行';
}

export function timeLabel(thread: Row, now: Date = new Date()): string {
  const raw = num(thread, 'updatedAt', num(thread, 'createdAt'));
  if (raw <= 0) return '';
  const when = new Date(raw < 100000000000 ? raw * 1000 : raw);
  if (!Number.isFinite(when.getTime())) return '';
  const minutes = Math.floor((now.getTime() - when.getTime()) / 60000);
  if (minutes === 0) return '刚刚';
  if (minutes > 0 && minutes < 60) return minutes + ' 分钟前';
  // 使用本地日历判断昨天，避免跨午夜后仍显示“几小时前”，也兼容夏令时切换。
  const day = new Date(when.getFullYear(), when.getMonth(), when.getDate()).getTime();
  if (minutes >= 0 && day === new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime()) {
    return Math.floor(minutes / 60) + ' 小时前';
  }
  if (day === new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1).getTime()) return '昨天';
  return (when.getFullYear() === now.getFullYear() ? '' : when.getFullYear() + '/') +
    (when.getMonth() + 1) + '/' + when.getDate();
}

export function capable(thread: Row, name: string): boolean {
  return flag(thread, 'managed') && str(thread, 'controlTarget') === 'shared' &&
    flag(obj(thread, 'capabilities'), name);
}

// 新建会话不能指定 Plan，也不能把主机返回的其它配置（如 approvalPolicy）原样回传。
export function settingsOf(source: Row, creating: boolean, includeFast: boolean = true): Row {
  const result: Row = {};
  // false 表示明确关闭，缺失才代表继承主机设置。不能通过 str 或真值判断过滤。
  if (includeFast && typeof source['fastMode'] === 'boolean') result['fastMode'] = source['fastMode'];
  for (const key of ['model', 'effort', 'approvalsReviewer', 'mode']) {
    if (creating && key === 'mode') continue;
    const value = str(source, key);
    if (value) result[key] = value === 'guardian_subagent' && key === 'approvalsReviewer' ? 'auto_review' : value;
  }
  return result;
}

export function decisions(request: Row): string[] {
  const method = str(request, 'method');
  const params = obj(request, 'params');
  if (method === 'item/permissions/requestApproval') return ['permissions', 'reject'];
  if (method !== 'item/fileChange/requestApproval' && method !== 'item/commandExecution/requestApproval') return [];
  const known = ['accept', 'decline', 'cancel'];
  if (!Object.keys(params).includes('availableDecisions')) return known;
  // 显式的空列表、未知决定和持久授权都不得退化为“本次允许”。
  const allowed = params['availableDecisions'];
  if (!Array.isArray(allowed)) return [];
  return known.filter((v: string) => (allowed as string[]).includes(v));
}

export function replyQuestion(turns: Row[]): Row {
  if (turns.length === 0) return {};
  const latest = turns[turns.length - 1];
  if (!['inProgress','completed'].includes(str(latest,'status'))) return {};
  const items = rows(latest, 'items');
  for (let i = items.length - 1; i >= 0; i--) {
    const entry = items[i];
    if (str(entry, 'type') === 'userMessage') break;
    if (str(entry, 'type') !== 'agentMessage') continue;
    if (str(entry, 'delivery') === 'async') {
      const questions = rows(entry, 'questions');
      if (str(entry, 'id') && questions.length &&
        questions.every((q: Row) => str(q,'title').trim().length > 0)) return entry;
      // 无表单的异步通知不代表已经回答早先的问题。
      continue;
    }
    if (str(entry, 'phase') === 'final_answer') break;
  }
  return {};
}

export function finalPlan(turns: Row[]): string {
  if (turns.length === 0) return '';
  const turn = turns[turns.length - 1];
  if (str(turn, 'status') !== 'completed' || flag(turn,'historyMore')) return '';
  const plans = rows(turn,'items').filter((item: Row) => str(item,'type') === 'plan');
  const plan = plans[plans.length - 1];
  return plan && str(plan,'text').trim() ? str(plan, 'id') : '';
}

// 消息增量可能早于 turn/started 到达。缺失的轮次仅临时占位，收到完整消息时直接覆盖，
// 不能把完整正文再追加到增量尾部。迟到的旧轮次完成事件不会停止新的执行。
export class Timeline {
  thread: Row = {};
  turns: Row[] = [];
  revision: number = 0;
  private statusRevision: number = 0;
  private turnRevision: number = 0;
  private settingsRevision: number = 0;

  apply(method: string, p: Row): void {
    if (str(p, 'threadId', str(obj(p, 'thread'), 'id')) !== str(this.thread, 'id')) return;
    const data = obj(p, 'turn');
    const tid = str(data, 'id', str(p, 'turnId', str(this.thread, 'activeTurnId')));
    const start = method === 'turn/started';
    if (method === 'thread/settings/updated') {
      this.settingsRevision = this.revision + 1;
      this.thread = patch(this.thread, { 'settings': obj(p, 'threadSettings') });
    } else if (method === 'thread/status/changed') {
      this.statusRevision = this.revision + 1;
      this.thread = patch(this.thread, { 'status': p['status'] });
    } else if (tid && (start || method === 'turn/completed')) {
      const previous = find(this.turns, tid);
      const turn = patch(patch(previous, data), { 'id': tid,
        'items': merge(rows(previous, 'items'), rows(data, 'items')) });
      this.turns = merge(this.turns, [turn]);
      if (start || tid === str(this.thread, 'activeTurnId')) {
        this.turnRevision = this.revision + 1;
        this.statusRevision = this.revision + 1;
        this.thread = patch(this.thread, { 'activeTurnId': start ? tid : '', 'status': start ? 'active' : 'idle' });
      }
    } else if (tid && method.startsWith('item/')) {
      const turn = patch({ 'id': tid, 'status': 'inProgress' }, find(this.turns, tid));
      const items = rows(turn, 'items');
      let item = obj(p, 'item');
      if (['item/agentMessage/delta', 'item/plan/delta', 'item/commandExecution/outputDelta'].includes(method)) {
        const id = str(p, 'itemId');
        const agent = method === 'item/agentMessage/delta';
        const plan = method === 'item/plan/delta';
        const field = agent || plan ? 'text' : 'aggregatedOutput';
        item = patch({ 'id': id, 'type': agent ? 'agentMessage' : plan ? 'plan' : 'commandExecution',
          'status': 'inProgress', 'phase': 'commentary' }, find(items, id));
        if (str(turn, 'status') === 'completed' || str(item, 'status') === 'completed') return;
        item[field] = (str(item, field) + str(p, 'delta')).slice(-1000000);
      } else if (method === 'item/completed' && str(item, 'type') === 'plan') {
        item = patch(item, { 'status': 'completed' });
      } else if (method !== 'item/started' && method !== 'item/completed') return;
      if (!str(item, 'id')) return;
      this.turns = merge(this.turns, [patch(turn, { 'items': merge(items, [item]) })]);
    } else return;
    this.revision++;
  }

  // 请求在途时可能已有新事件。优先保留新文字，补上快照里更早的轮次，随后再次校准。
  sync(result: Row, revision: number, paged: boolean): void {
    const changed = revision !== this.revision;
    const summary = obj(result, 'thread');
    // 主机的轻量时间线会把工具详情折回摘要。只复用同轮、同编号、同类型且
    // 已结束的详情，防止后台刷新让已展开的差异消失，运行中的输出仍以最新数据为准。
    const snapshot = rows(result, 'turns').map((turn: Row): Row => {
      const previous = find(this.turns, str(turn, 'id'));
      if (!str(previous, 'id') || str(turn, 'itemsView') !== 'timeline') return turn;
      const items = rows(turn, 'items').map((item: Row): Row => {
        if (!flag(item, 'detailsDeferred')) return item;
        const cached = find(rows(previous, 'items'), str(item, 'id'));
        if (cached['detailsDeferred'] !== false || str(cached,'type') !== str(item,'type') ||
          str(cached,'status') !== str(item,'status') || str(item,'status') === 'inProgress') return item;
        return patch(patch(cached, item), { 'detailsDeferred': false });
      });
      return patch(turn, { 'items': items });
    });
    // 初次打开时，主机可能把列表中的只读历史恢复成可写会话。只保留确实发生
    // 变化的字段，不能让并发到达的一段文字把详情返回的写权限覆盖掉。
    const next = patch(this.thread, summary);
    if (this.statusRevision > revision) next['status'] = this.thread['status'];
    if (this.turnRevision > revision) next['activeTurnId'] = this.thread['activeTurnId'];
    if (this.settingsRevision > revision) next['settings'] = this.thread['settings'];
    this.thread = next;
    if (!changed) {
      this.turns = paged ? merge(this.turns, snapshot) : snapshot;
      return;
    }
    const live = this.turns.map((turn: Row) => {
      const earlier = find(snapshot, str(turn,'id'));
      return patch(patch(earlier, turn), { 'items': merge(rows(earlier, 'items'), rows(turn, 'items')) });
    });
    const recent = merge(snapshot, live);
    this.turns = paged ? merge(live, recent) : recent;
  }
}
