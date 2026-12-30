import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api.dart';
import '../motion/remote_motion.dart';
import '../theme/remote_theme.dart';

/// 顺序与 Codex 的强度档位一致。名称和说明只用于本地显示，提交时保留原协议值。
const _levels = {
  'none': ('无', '关闭额外推理，适合直接回答。'),
  'minimal': ('最少', '尽量减少推理，适合简单指令。'),
  'low': ('轻度', '优先响应速度，适合简单修改。'),
  'medium': ('中', '兼顾速度与推理深度，适合日常任务。'),
  'high': ('高', '深入分析，适合复杂问题。'),
  'xhigh': ('极高', '更充分地推理，适合多步骤问题。'),
  'max': ('最高', '使用最大推理深度，适合高难度问题。'),
  'ultra': ('Ultra', '以最大深度推理，并自动分派子任务。'),
  'persistent': ('持续', '持续推进需要长时间处理的任务。'),
};

String effortLabel(String value) =>
    value.isEmpty ? '模型默认' : _levels[value]?.$1 ?? value;

/// 刻度只取自当前模型。去重并排序，未知扩展按目录原顺序追加。
/// 不能在滑动中随当前值增减刻度，否则手指留在原位也会突然跳档。
List<String> effortOptions(Json? model) {
  final available = objects(model?['efforts'])
      .map((item) => item['reasoningEffort'])
      .whereType<String>()
      .where((id) => id.isNotEmpty)
      .toSet();
  return [
    for (final id in _levels.keys)
      if (available.remove(id)) id,
    ...available,
  ];
}

/// 让原生 Slider 处理手势竞争、键盘与读屏增减。标题和说明独立于手指位置，
/// 在窄屏或系统大字下也能完整读出当前档位。
class EffortSlider extends StatelessWidget {
  const EffortSlider({
    super.key,
    required this.model,
    required this.value,
    required this.onChanged,
  });

  final Json? model;
  final String value;
  final ValueChanged<String>? onChanged;

  Widget _badge(BuildContext context, String current, int index, int count) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // 四根短柱随相对强度依次点亮，不假定所有模型都有七档。
    final lit = index >= 0 && count > 1
        ? 1 + (3 * index / (count - 1)).round()
        : 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (lit > 0) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < 4; i++)
                  AnimatedContainer(
                    duration: RemoteMotion.duration(
                      context,
                      RemoteMotion.quick,
                    ),
                    width: 3,
                    height: 5 + 3.0 * i,
                    margin: const EdgeInsets.only(right: 2),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      color: colors.primary.withValues(
                        alpha: i < lit ? 1 : .22,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              effortLabel(current),
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.primary,
                fontWeight: RemoteTheme.emphasis,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final levels = effortOptions(model);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // 未指定时仅预览模型默认值，不在构建时悄悄写入草稿。目录暂时不可用
    // 或原档位已下架时仍显示真实选择，避免自动把历史值换成第一档。
    final current = value.isEmpty
        ? (model?['defaultEffort']?.toString() ?? '')
        : value;
    final index = levels.indexOf(current);
    final note = current.isNotEmpty && index < 0 && levels.isNotEmpty
        ? '当前档位不在模型目录中，可重新选择。'
        : _levels[current]?.$2 ?? (current.isEmpty ? '使用模型默认的思考强度。' : '');
    void select(String level) {
      if (level == value || onChanged == null) return;
      HapticFeedback.selectionClick();
      onChanged!(level);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text('思考强度', style: theme.textTheme.labelLarge)),
            Flexible(child: _badge(context, current, index, levels.length)),
          ],
        ),
        if (levels.length > 1) ...[
          Semantics(
            label: '思考强度',
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 8,
                trackShape: const RoundedRectSliderTrackShape(),
                activeTrackColor: colors.primary,
                inactiveTrackColor: colors.outlineVariant,
                activeTickMarkColor: colors.surface,
                inactiveTickMarkColor: colors.onSurfaceVariant,
                tickMarkShape: const RoundSliderTickMarkShape(
                  tickMarkRadius: 2,
                ),
                overlayColor: colors.primary.withValues(alpha: .14),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 21),
                thumbShape: _EffortThumb(colors.surface),
                thumbColor: colors.primary,
              ),
              child: SizedBox(
                height: 48,
                child: Slider(
                  value: index < 0 ? 0 : index.toDouble(),
                  max: (levels.length - 1).toDouble(),
                  divisions: levels.length - 1,
                  semanticFormatterCallback: (v) =>
                      effortLabel(levels[v.round()]),
                  onChanged: onChanged == null
                      ? null
                      : (v) => select(levels[v.round()]),
                ),
              ),
            ),
          ),
          // 每个标记与轨道的对应刻度同心。空间不够时只保留端点，滑块仍逐档吸附。
          LayoutBuilder(
            builder: (context, box) {
              final compact =
                  box.maxWidth / levels.length <
                  MediaQuery.textScalerOf(context).scale(12) * 2.8;
              final labels = compact ? [levels.first, levels.last] : levels;
              final width = (box.maxWidth / labels.length).clamp(
                0.0,
                compact ? 96.0 : 48.0,
              );
              return Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final id in labels)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onChanged == null ? null : () => select(id),
                      child: SizedBox(
                        width: width,
                        child: AnimatedDefaultTextStyle(
                          duration: RemoteMotion.duration(
                            context,
                            RemoteMotion.press,
                          ),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelMedium!.copyWith(
                            fontWeight: id == current
                                ? RemoteTheme.emphasis
                                : FontWeight.w400,
                            color: id == current
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                          child: Text(
                            effortLabel(id),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ] else if (levels.length == 1 && index < 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onChanged == null ? null : () => select(levels.single),
              child: Text('使用${effortLabel(levels.single)}'),
            ),
          ),
        if (note.isNotEmpty) ...[
          const SizedBox(height: 8),
          RemoteSwap(
            alignment: Alignment.centerLeft,
            child: Text(
              note,
              key: ValueKey(note),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 按下时让圆环和内芯一起放大。直接复用 Slider 的动画和焦点，松手后
/// 自然回落，拖动时不创建额外的控制器，也不会影响刻度与命中位置。
class _EffortThumb extends SliderComponentShape {
  const _EffortThumb(this.surface);
  final Color surface;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      const Size.square(24);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final color = Color.lerp(
      sliderTheme.disabledThumbColor,
      sliderTheme.thumbColor,
      enableAnimation.value,
    )!;
    final radius = 12 + 2 * activationAnimation.value;
    final canvas = context.canvas;
    canvas.drawShadow(
      Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
      color,
      3,
      false,
    );
    canvas.drawCircle(center, radius, Paint()..color = color);
    canvas.drawCircle(center, radius - 6, Paint()..color = surface);
  }
}
