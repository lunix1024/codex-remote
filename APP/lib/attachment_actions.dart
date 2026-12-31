import 'package:flutter/material.dart';

/// 标题与进度条共用同一套二进制单位。小文件保留字节数，不能把非空文件显示成 0 MB。
String attachmentBytes(int size) {
  if (size < 1024) return '$size B';
  if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KiB';
  return '${(size / (1024 * 1024)).toStringAsFixed(1)} MiB';
}

/// 没有可直接显示的正文时，只在中间解释文件状态，所有操作仍留在统一的底栏。
class AttachmentMessage extends StatelessWidget {
  const AttachmentMessage({
    super.key,
    this.icon = Icons.insert_drive_file_outlined,
    required this.title,
    required this.message,
  });
  final IconData icon;
  final String title, message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Icon(icon, size: 44, color: colors.primary),
                ),
              ),
              const SizedBox(height: 22),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.6,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 所有可读取的附件只挂载一次底栏。预览操作在左，下载在右，单一操作占满整行。
/// 同一位置显示传输状态，避免在下载过程中重复打开系统保存窗口。
class AttachmentActions extends StatelessWidget {
  const AttachmentActions({
    super.key,
    required this.busy,
    required this.downloading,
    required this.choosing,
    required this.received,
    required this.total,
    required this.download,
    required this.primary,
    required this.primaryIcon,
    required this.onPrimary,
    required this.extra,
    required this.onExtra,
  });
  final bool busy, downloading, choosing;
  final int received;
  final int? total;
  final String? primary, extra;
  final IconData primaryIcon;
  final VoidCallback download, onPrimary, onExtra;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          top: BorderSide(color: colors.outlineVariant, width: .6),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 560,
              maxHeight: MediaQuery.sizeOf(context).height * .45,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: downloading ? _progress(context) : _buttons(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buttons() {
    final preview = primary == null
        ? null
        : FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 50),
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            onPressed: busy ? null : onPrimary,
            icon: Icon(primaryIcon, size: 19),
            label: Text(primary!, textAlign: TextAlign.center),
          );
    const label = Text('下载原件', textAlign: TextAlign.center);
    const icon = Icon(Icons.download_outlined, size: 20);
    final save = preview == null
        ? FilledButton.icon(
            onPressed: busy ? null : download,
            icon: icon,
            label: label,
            style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
          )
        : OutlinedButton.icon(
            onPressed: busy ? null : download,
            icon: icon,
            label: label,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 50),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 296 ||
            MediaQuery.textScalerOf(context).scale(14) > 17;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (extra != null)
              TextButton(onPressed: busy ? null : onExtra, child: Text(extra!)),
            if (preview != null && !stacked)
              Row(
                children: [
                  Expanded(flex: 3, child: preview),
                  const SizedBox(width: 10),
                  Expanded(flex: 2, child: save),
                ],
              )
            else ...[
              if (preview != null) ...[preview, const SizedBox(height: 10)],
              save,
            ],
          ],
        );
      },
    );
  }

  Widget _progress(BuildContext context) {
    // 未知总量时只报已收字节。写入缓存并校验完毕前，即使收到最后一块也不提前报告完成。
    final size = total;
    final percent = choosing
        ? 100
        : size != null && size > 0
        ? (received * 100 ~/ size).clamp(0, 99)
        : null;
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          children: [
            Text(
              choosing ? '请选择保存位置' : '正在下载…',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (percent != null)
              Text(
                '$percent%',
                style: TextStyle(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        const SizedBox(height: 9),
        LinearProgressIndicator(
          value: percent == null ? null : percent / 100,
          minHeight: 6,
          borderRadius: BorderRadius.circular(4),
        ),
        const SizedBox(height: 7),
        Text(
          size == null
              ? '已下载 ${attachmentBytes(received)}'
              : '${attachmentBytes(received)} / ${attachmentBytes(size)}',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: colors.onSurfaceVariant),
        ),
      ],
    );
  }
}
