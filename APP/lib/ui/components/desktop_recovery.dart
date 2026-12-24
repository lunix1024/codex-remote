import 'package:flutter/material.dart';

import '../../workbench.dart';

/// 首页与会话共用一份故障提示。主机只返回可以执行的动作，客户端不按文案猜测。
class DesktopRecovery extends StatelessWidget {
  const DesktopRecovery({super.key, required this.w});

  final Workbench w;

  Future<void> _repair(
    BuildContext context,
    String action,
    String ticket,
  ) async {
    final client = w.api;
    final restart = action == 'restart';
    if (restart) {
      // 结束方式由目标主机决定，不能从手机或客户端的操作系统推断。
      // 旧主机没有 forceStop，保留原来的正常重启提示。
      final forceStop = w.recovery['forceStop'] == true;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('确认重启桌面应用？'),
          scrollable: true,
          content: Text(
            '将${forceStop ? "立即强制结束" : "关闭"}并重新打开「${w.hostLabel}」上的 Codex。'
            '如果 Codex 集成在 ChatGPT 中，整个 ChatGPT 应用都会退出。\n\n'
            '当前无法确认任务状态，重启可能中断正在执行的任务。'
            '${forceStop ? "未保存的内容可能丢失。" : ""}',
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认重启'),
            ),
          ],
        ),
      );
      if (accepted != true || !context.mounted || w.api != client) return;
    }
    // 弹窗打开期间可能已经自动恢复，工作台还会核对主机下发的原始票据。
    await w.repairDesktop(action, ticket, confirmRestart: restart);
  }

  @override
  Widget build(BuildContext context) {
    final state = w.recovery;
    final action = state['action'], ticket = state['ticket'];
    final available =
        state['phase'] == 'available' &&
        (action == 'start' || action == 'restart') &&
        ticket is String &&
        ticket.isNotEmpty;
    final busy =
        w.repairBusy ||
        const {
          'starting',
          'checking',
          'verifying',
          'launching',
          'restarting',
          'connecting',
        }.contains(state['phase']);
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 8),
        child: Column(
          children: [
            Row(
              children: [
                if (busy)
                  const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    Icons.desktop_access_disabled_outlined,
                    size: 20,
                    color: colors.primary,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(state['message']?.toString() ?? 'Codex 桌面离线。'),
                  ),
                ),
              ],
            ),
            if (!busy)
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: w.refreshStatus,
                      child: const Text('刷新状态'),
                    ),
                    if (available)
                      FilledButton.tonal(
                        onPressed: () =>
                            _repair(context, action as String, ticket),
                        child: Text(action == 'start' ? '启动 Codex' : '一键修复'),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
