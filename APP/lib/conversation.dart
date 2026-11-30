import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'workbench.dart';
import 'requests.dart';

/// 对话列表保存滚动位置；只有用户接近底部时才跟随流式回复，阅读历史不会被抢走。
class Conversation extends StatefulWidget {
  const Conversation({super.key, required this.w});
  final Workbench w;
  @override
  State<Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<Conversation> {
  final scroll = ScrollController();
  final input = TextEditingController();
  String? threadId;
  bool follow = true;
  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (scroll.hasClients) follow = scroll.position.extentAfter < 120;
    });
  }

  @override
  void dispose() {
    scroll.dispose();
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w;
    final changed = threadId != w.selected?['id'];
    if (changed) {
      threadId = w.selected?['id'];
      follow = true;
    }
    if (input.text != w.draft) {
      input.value = TextEditingValue(
        text: w.draft,
        selection: TextSelection.collapsed(offset: w.draft.length),
      );
    }
    if (follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients) {
          scroll.jumpTo(scroll.position.maxScrollExtent);
        }
      });
    }
    final children = <Widget>[
      if (w.turnCursor != null)
        Center(
          child: TextButton(
            onPressed: w.loadingOlder
                ? null
                : () async {
                    follow = false;
                    final before = scroll.hasClients
                        ? scroll.position.maxScrollExtent
                        : 0.0;
                    final offset = scroll.hasClients ? scroll.offset : 0.0;
                    await w.older();
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && scroll.hasClients) {
                        scroll.jumpTo(
                          (offset + scroll.position.maxScrollExtent - before)
                              .clamp(0, scroll.position.maxScrollExtent),
                        );
                      }
                    });
                  },
            child: Text(w.loadingOlder ? '正在读取…' : '加载更早的消息'),
          ),
        ),
      for (final turn in w.turns) ..._turn(turn, w),
      if (w.turns.isEmpty && !w.loadingDetail && w.detailError.isEmpty)
        const Padding(
          padding: EdgeInsets.all(32),
          child: Text('会话已准备好，发送消息开始工作。', textAlign: TextAlign.center),
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          if (w.loadingDetail && w.turns.isEmpty)
            const LinearProgressIndicator(minHeight: 2),
          if (w.detailError.isNotEmpty)
            ListTile(
              title: Text(w.detailError),
              trailing: TextButton(
                onPressed: w.refreshDetail,
                child: const Text('重试'),
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                RefreshIndicator(
                  onRefresh: w.refreshDetail,
                  child: ListView(
                    controller: scroll,
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                    children: children,
                  ),
                ),
                Positioned(
                  bottom: 8,
                  right: 12,
                  child: IconButton.filledTonal(
                    tooltip: '回到最新消息',
                    onPressed: () {
                      follow = true;
                      scroll.animateTo(
                        scroll.position.maxScrollExtent,
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                      );
                    },
                    icon: const Icon(Icons.arrow_downward),
                  ),
                ),
              ],
            ),
          ),
          if (w.requests.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(
                // 按键盘弹出后的实际可用高度分配审批区，短屏也留出消息输入空间。
                maxHeight: constraints.maxHeight * .35,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(
                  children: [
                    for (final r in w.requests.where(
                      (r) => r['status'] != 'resolved',
                    ))
                      RequestCard(
                        key: ValueKey('${threadId}_${r['id']}'),
                        w: w,
                        request: r,
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: !w.capable('send')
                ? Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        w.loadingDetail
                            ? '正在确认会话状态…'
                            : w.selected?['controlReason'] ??
                                  '当前会话仅供查看。请在共享 Codex 桌面打开，或新建会话。',
                      ),
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: input,
                          minLines: 1,
                          maxLines: constraints.maxHeight < 400 ? 2 : 6,
                          maxLength: 50000,
                          onChanged: w.setDraft,
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: w.active ? '补充指令…' : '描述你的任务…',
                            filled: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 52,
                        child: FilledButton(
                          onPressed: w.canSend
                              ? () {
                                  follow = true;
                                  w.send();
                                }
                              : null,
                          child: Text(w.active ? '追加' : '发送'),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  List<Widget> _turn(Json turn, Workbench w) {
    final result = <Widget>[];
    var tools = <Json>[];
    void flush() {
      if (tools.isNotEmpty) {
        result.add(
          ToolGroup(
            key: ValueKey('${threadId}_${turn['id']}_${tools.first['id']}'),
            items: List.of(tools),
            w: w,
          ),
        );
        tools = [];
      }
    }

    for (final item in objects(turn['items'])) {
      final type = item['type'];
      if (['reasoning', 'contextCompaction'].contains(type)) continue;
      if (['userMessage', 'agentMessage'].contains(type)) {
        flush();
        result.add(
          Message(key: ValueKey('${threadId}_${item['id']}'), item: item, w: w),
        );
      } else {
        tools.add(item);
      }
    }
    flush();
    if (turn['error'] != null) {
      result.add(
        Text(
          readable(turn['error']),
          style: const TextStyle(color: Colors.red),
        ),
      );
    }
    return result;
  }
}

class Message extends StatelessWidget {
  const Message({super.key, required this.item, required this.w});
  final Json item;
  final Workbench w;
  @override
  Widget build(BuildContext context) {
    final user = item['type'] == 'userMessage';
    final parts = objects(item['content']);
    final text = user
        ? parts
              .map((part) => part['text'] ?? '')
              .where((t) => t.toString().isNotEmpty)
              .join('\n')
        : readable(item['text']);
    if (!user && text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 840),
          padding: EdgeInsets.all(user ? 14 : 4),
          decoration: user
              ? BoxDecoration(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(16),
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                user ? '你' : 'Codex',
                style: Theme.of(context).textTheme.labelMedium
                    ?.copyWith(color: Theme.of(context).colorScheme.primary),
              ),
              const SizedBox(height: 8),
              if (text.isNotEmpty)
                MarkdownBody(
                  data: text,
                  selectable: true,
                  onTapLink: (_, href, _) {
                    if (href != null) openReference(context, w, href);
                  },
                  imageBuilder: (uri, title, alt) => AttachmentButton(
                    w: w,
                    source: uri.toString(),
                    name: alt ?? title ?? '图片',
                  ),
                ),
              if (user)
                for (final part in parts)
                  if (['localImage', 'image', 'mention'].contains(part['type']))
                    AttachmentButton(
                      w: w,
                      source: part['path'] ?? part['url'] ?? '',
                      name: part['name'] ?? '图片或文件',
                    ),
            ],
          ),
        ),
      ),
    );
  }
}

class ToolGroup extends StatelessWidget {
  const ToolGroup({super.key, required this.items, required this.w});
  final List<Json> items;
  final Workbench w;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        title: Text(
          '执行过程 · ${items.length} 项',
          style: const TextStyle(fontSize: 14),
        ),
        subtitle:
            items.any(
              (i) =>
                  i['status'] == 'failed' ||
                  (i['exitCode'] is num && i['exitCode'] != 0),
            )
            ? const Text('包含失败操作', style: TextStyle(color: Colors.red))
            : null,
        leading: const Icon(Icons.terminal, size: 20),
        children: [for (final item in items) _tool(context, item)],
      ),
    ),
  );
  Widget _tool(BuildContext context, Json item) {
    const names = {
      'commandExecution': '运行命令',
      'fileChange': '修改文件',
      'webSearch': '检索网页',
      'imageView': '查看图片',
      'imageGeneration': '生成图片',
      'mcpToolCall': '调用工具',
      'dynamicToolCall': '调用工具',
      'autoApprovalReview': '自动审核',
      'collabAgentToolCall': '协作任务',
    };
    var output =
        item['aggregatedOutput'] ??
        item['output'] ??
        item['result'] ??
        item['error'];
    if (item['type'] == 'imageGeneration') output = item['error'];
    if (item['type'] == 'fileChange') {
      output = objects(item['changes'])
          .map(
            (change) =>
                '${change['path']}\n${change['diff'] ?? readable(change['kind'])}',
          )
          .join('\n\n');
    }
    final text = readable(output);
    return ExpansionTile(
      key: ValueKey(item['id']),
      title: Text(
        names[item['type']] ?? item['tool'] ?? item['type'] ?? '工具活动',
        style: const TextStyle(fontSize: 13),
      ),
      subtitle: Text(
        '${statusLabel(item['status'])}${item['exitCode'] != null ? ' · 退出码 ${item['exitCode']}' : ''}',
      ),
      childrenPadding: const EdgeInsets.all(12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item['command'] != null)
          SelectableText(
            readable(item['command']),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        if (text.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: SingleChildScrollView(
              child: SelectableText(
                text.length > 80000
                    ? '仅显示最后 80,000 字符\n${text.substring(text.length - 80000)}'
                    : text,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
        if (item['type'] == 'imageView')
          AttachmentButton(w: w, source: item['path'] ?? '', name: '查看图片'),
        if (item['type'] == 'imageGeneration')
          AttachmentButton(
            w: w,
            source: item['savedPath'] ?? item['result'] ?? '',
            name: '生成的图片',
            bareImage: item['savedPath'] == null,
          ),
        for (final change in objects(item['changes']))
          if (change['path'] != null)
            AttachmentButton(
              w: w,
              source: change['path'],
              name: p.windows.basename(change['path']),
            ),
        for (final part in objects(item['contentItems']))
          if (['inputImage', 'input_image'].contains(part['type']))
            AttachmentButton(
              w: w,
              source: part['imageUrl'] ?? part['image_url'] ?? '',
              name: '工具图片',
            ),
      ],
    );
  }
}

/// 相对路径始终以主机会话目录解析，不把主机路径当作手机文件路径。
String? hostPath(String source, String? cwd) {
  var value = source.trim();
  if (value.startsWith('file:')) {
    try {
      value = Uri.parse(value).toFilePath(windows: true);
    } catch (_) {
      return null;
    }
  }
  if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value) || value.startsWith('\\\\')) {
    return p.windows.normalize(value);
  }
  if (value.startsWith('/')) return p.posix.normalize(value);
  if (value.isEmpty ||
      cwd == null ||
      cwd.isEmpty ||
      Uri.tryParse(value)?.hasScheme == true) {
    return null;
  }
  final path = RegExp(r'^[A-Za-z]:').hasMatch(cwd) || cwd.startsWith('\\\\')
      ? p.windows
      : p.posix;
  return path.normalize(path.join(cwd, value));
}

Future<void> openReference(
  BuildContext context,
  Workbench w,
  String source,
) async {
  final uri = Uri.tryParse(source);
  if (uri != null && ['http', 'https'].contains(uri.scheme)) {
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
        context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法打开链接，请长按复制。')));
    }
  } else {
    await showAttachment(context, w, source, source);
  }
}

class AttachmentButton extends StatelessWidget {
  const AttachmentButton({
    super.key,
    required this.w,
    required this.source,
    required this.name,
    this.bareImage = false,
  });
  final Workbench w;
  final String source, name;
  final bool bareImage;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: OutlinedButton.icon(
      onPressed: () =>
          showAttachment(context, w, source, name, bareImage: bareImage),
      icon: const Icon(Icons.attach_file, size: 18),
      label: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
    ),
  );
}

Future<void> showAttachment(
  BuildContext context,
  Workbench w,
  String source,
  String name, {
  bool bareImage = false,
}) async {
  final client = w.api;
  final cwd = w.selected?['cwd']?.toString();
  final uri = Uri.tryParse(source);
  // 远端图片只在用户主动点击后读取，不附加主机 Cookie。
  if (uri != null && ['http', 'https'].contains(uri.scheme)) {
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(title: Text(name)),
          body: Center(
            child: InteractiveViewer(
              maxScale: 5,
              child: Image.network(
                source,
                errorBuilder: (_, _, _) => const Text('图片加载失败'),
              ),
            ),
          ),
        ),
      ),
    );
    return;
  }
  final future = (() async {
    if (source.startsWith('data:image/') || bareImage) {
      final bytes = base64Decode(
        source.contains(',')
            ? source.substring(source.indexOf(',') + 1)
            : source,
      );
      return (bytes: Uint8List.fromList(bytes), mime: 'image/png');
    }
    final path = hostPath(source, cwd);
    if (path == null || client == null) {
      throw ApiException('缺少可读取的主机文件路径，请在 Codex 桌面查看。');
    }
    return client.file(path);
  })();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(title: Text(name)),
        body: FutureBuilder(
          future: future,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('无法预览：${snapshot.error}'),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final file = snapshot.data!;
            if (file.mime.startsWith('image/')) {
              return Center(
                child: InteractiveViewer(
                  maxScale: 6,
                  child: Image.memory(
                    file.bytes,
                    errorBuilder: (_, _, _) => const Text('图片格式无法识别'),
                  ),
                ),
              );
            }
            if (file.mime.startsWith('text/')) {
              return SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: SelectableText(
                  utf8.decode(file.bytes),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                ),
              );
            }
            return const Center(child: Text('此文件格式暂不支持预览。'));
          },
        ),
      ),
    ),
  );
}
