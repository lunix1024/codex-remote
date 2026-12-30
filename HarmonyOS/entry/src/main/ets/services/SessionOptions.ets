import { Row, rows, str, flag } from '../network/Protocol';
import { patch, settingsOf } from './Timeline';

const order: string[] = ['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra', 'persistent'];
const names: Record<string, string> = { 'none': '无', 'minimal': '最少', 'low': '轻度', 'medium': '中',
  'high': '高', 'xhigh': '极高', 'max': '最高', 'ultra': 'Ultra', 'persistent': '持续' };
const effortNotes: Record<string, string> = {
  'none': '关闭额外推理，适合直接回答。',
  'minimal': '尽量减少推理，适合简单指令。',
  'low': '优先响应速度，适合简单修改。',
  'medium': '兼顾速度与推理深度，适合日常任务。',
  'high': '深入分析，适合复杂问题。',
  'xhigh': '更充分地推理，适合多步骤问题。',
  'max': '使用最大推理深度，适合高难度问题。',
  'ultra': '以最大深度推理，并自动分派子任务。',
  'persistent': '持续推进需要长时间处理的任务。'
};

export function effortNote(levels: string[], current: string): string {
  if (!current) return '使用模型默认的思考强度。';
  if (levels.length && !levels.includes(current)) return '当前档位不在模型目录中，可重新选择。';
  return effortNotes[current] || '';
}

export function effortLabel(effort: string): string {
  return effort ? names[effort] || effort : '模型默认';
}

// 未指定模型时取主机标记的默认项。已下架模型不能借用其它模型的加速能力。
export function sessionModel(options: Row, value: Row): Row {
  const id = str(value, 'model');
  return rows(options, 'models').find((item: Row) => id ? str(item, 'id') === id : flag(item, 'isDefault')) ?? {};
}

// 主机默认值只用于新建预览，用户不切换就不写入偏好。已有会话以实际回执为准。
export function fastSelected(value: Row, model: Row, creating: boolean): boolean {
  if (typeof value['fastMode'] === 'boolean') return flag(value, 'fastMode');
  return creating && flag(model, 'defaultFast');
}

export function reviewerLabel(value: string): string {
  if (value === 'user') return '请求批准';
  if (value === 'auto_review' || value === 'guardian_subagent') return '帮我批准';
  return '主机设置';
}

// 主机只返回当前模型实际支持的档位。按桌面端顺序展示常见档位，未识别的扩展值
// 按收到的顺序附在末尾。刻度数量不随草稿变化，防止在拖动过程中出现跳档。
export function effortOptions(model: Row): string[] {
  const actual = new Set<string>();
  for (const option of rows(model, 'efforts')) {
    const effort = str(option, 'reasoningEffort');
    if (effort) actual.add(effort);
  }
  const choices = order.filter((effort: string) => actual.has(effort));
  for (const effort of Array.from(actual)) {
    if (!order.includes(effort)) choices.push(effort);
  }
  return choices;
}

// 用户切换模型后，仅在新目录仍有相同档位时沿用原值，否则选用主机声明的默认档位。
// 目录没有默认值时交由模型决定，审批选择和普通/Plan 模式保持原样。
export function changeModel(value: Row, model: Row, creating: boolean): Row {
  const current = str(value, 'effort');
  const available = effortOptions(model);
  const next = current && available.includes(current) ? current : str(model, 'defaultEffort');
  const result = settingsOf(patch(value, { 'model': str(model, 'id'), 'effort': next }), creating);
  // 显式清空旧模型的加速设置，否则桌面会继续保留 priority。
  if (flag(value, 'fastMode') && !flag(model, 'supportsFast')) result['fastMode'] = false;
  return result;
}

// 主机收到 approvalsReviewer 时会同时重设审批策略。编辑已有会话只提交本次
// 改过的字段，避免只换模型却覆盖电脑端刚刚调整的审核权限。以打开时的快照
// 为基准，不能用实时刷新的设置来推断用户改了什么。新建会话仍需完整偏好。
export function changedSettings(initial: Row, draft: Row, modeLocked: boolean): Row {
  const before = settingsOf(initial, false);
  const edited = settingsOf(draft, false);
  const changes: Row = {};
  for (const key of Object.keys(edited)) {
    if (key === 'mode' && modeLocked) continue;
    if (edited[key] !== before[key]) changes[key] = edited[key];
  }
  return changes;
}

// 设置面板在选模型时不销毁，手机返回键和顶部返回箭头都只回到上一层。
// 用单一页名记录层级，避免在切换会话后误用上个面板残留的“正在选择”标记。
export function sessionPage(page: string): boolean {
  return ['new', 'directory', 'new-settings', 'new-models', 'settings', 'models'].includes(page);
}

export function previousSessionPage(page: string): string {
  if (page === 'new-models') return 'new-settings';
  if (page === 'models') return 'settings';
  if (page === 'new-settings' || page === 'directory') return 'new';
  return 'chat';
}

export function displayModel(options: Row, id: string): string {
  const active = rows(options, 'models').find((item: Row) => str(item, 'id') === id);
  return (active ? str(active, 'name') : '') || id || '主机默认';
}

// 主机有时只给出已选编号，或者旧模型已从目录下架。当前值仍需可见、可返回，
// 不能用目录第一项代替它，也不能把下架提示当成真实模型名发给主机。
export function modelChoices(options: Row, id: string, query: string): Row[] {
  const models = rows(options, 'models').filter((item: Row) => !!str(item, 'id'));
  if (!models.some((item: Row) => str(item, 'id') === id)) {
    models.unshift({ 'id': id, 'name': id || '主机默认',
      'hint': id ? '当前模型，主机暂未提供目录信息' : '' });
  }
  const keyword = query.trim().toLowerCase();
  if (!keyword) return models;
  return models.filter((item: Row) => (str(item, 'name') + ' ' + str(item, 'id')).toLowerCase().includes(keyword));
}
