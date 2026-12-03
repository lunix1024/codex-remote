import 'dart:ui';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../motion/remote_motion.dart';

/// 雾蓝工作台的统一视觉定义。尺寸参考 dsh-Go 的 MIT 主题规范，
/// 材质与页面实现使用本项目自己的状态和控件，不依赖 DSH 运行时。
abstract final class RemoteTheme {
  static const primary = Color(0xff4f68b0);
  static const readingWidth = 720.0;
  static const gutter = 16.0;
  static const floatInset = 12.0;
  static const chromeSize = 44.0;
  static const composerRadius = 28.0;
  static const press = RemoteMotion.press;
  static const quick = RemoteMotion.quick;
  static const structural = RemoteMotion.structural;

  /// 顶栏和时间线上边距使用同一高度公式，放大字体后仍保持首条消息可读。
  static double headerHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return MediaQuery.paddingOf(context).top +
        math.max(
          chromeSize,
          scaler.scale(15) * 1.2 + scaler.scale(10) * 1.3 + 16,
        ) +
        20;
  }

  static Duration motion(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

  static ThemeData build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: brightness,
        ).copyWith(
          primary: dark ? const Color(0xffadbeff) : primary,
          surface: dark ? const Color(0xff191d2a) : const Color(0xfff1f3fc),
          secondaryContainer: dark
              ? const Color(0xff303c60)
              : const Color(0xffdce5ff),
        );
    final fill = dark ? const Color(0xff272c3c) : const Color(0xfffafbff);
    final border = scheme.outlineVariant.withValues(alpha: .35);
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(20),
      side: BorderSide(color: border, width: .6),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: Colors.transparent,
      textTheme: ThemeData(brightness: brightness).textTheme
          .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: fill.withValues(alpha: .86),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 6),
        shape: shape,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: fill,
        surfaceTintColor: Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(28),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: fill,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: scheme.surface,
        elevation: 0,
      ),
      listTileTheme: ListTileThemeData(
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: fill.withValues(alpha: .85),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 16,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(color: border),
        ),
        alignLabelWithHint: true,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(28),
          ),
        ).copyWith(foregroundBuilder: RemoteMotion.buttonFeedback),
      ),
      textButtonTheme: const TextButtonThemeData(
        style: ButtonStyle(foregroundBuilder: RemoteMotion.buttonFeedback),
      ),
      outlinedButtonTheme: const OutlinedButtonThemeData(
        style: ButtonStyle(foregroundBuilder: RemoteMotion.buttonFeedback),
      ),
      iconButtonTheme: const IconButtonThemeData(
        style: ButtonStyle(foregroundBuilder: RemoteMotion.buttonFeedback),
      ),
      expansionTileTheme: ExpansionTileThemeData(
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: scheme.primary,
      ),
    );
  }
}

/// 背景单独隔离重绘：消息流式更新时，不重新绘制整屏渐变光晕。
/// 放在 Navigator 外侧，使连接页、抽屉和预览页共享同一套背景。
class RemoteBackdrop extends StatelessWidget {
  const RemoteBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? const [
                        Color(0xff222d47),
                        Color(0xff191d2a),
                        Color(0xff292237),
                      ]
                    : const [
                        Color(0xffdce6ff),
                        Color(0xfff3f4fc),
                        Color(0xffeee8f6),
                      ],
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// 玻璃只用于浮动控件；列表卡片使用普通填充，避免每条消息都采样背景。
/// 高对比度或系统减少动画时使用实底，保证低成本且文字清楚。
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.radius = 28,
    this.padding = const EdgeInsets.all(8),
    this.blur = true,
    this.grouped = false,
  });
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final bool blur;
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final media = MediaQuery.of(context);
    final sample = blur && !media.highContrast && !media.disableAnimations;
    final base = dark ? const Color(0xff303647) : Colors.white;
    final content = DecoratedBox(
      decoration: BoxDecoration(
        color: base.withValues(alpha: sample ? .72 : .98),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: Colors.white.withValues(alpha: dark ? .10 : .7),
          width: .7,
        ),
      ),
      child: Padding(padding: padding, child: child),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: const Color(0xff26345b).withValues(alpha: dark ? .14 : .07),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: sample
            ? grouped
                  ? BackdropFilter.grouped(
                      filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                      child: content,
                    )
                  : BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                      child: content,
                    )
            : content,
      ),
    );
  }
}

/// 表单面板统一处理键盘和短屏约束，沿用调用方原有提交回调。
/// 收起面板仅返回路由结果，不产生审批决策或业务请求。
Future<T?> showRemoteSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: RemoteMotion.style(context),
  builder: (context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .88,
      ),
      child: builder(context),
    ),
  ),
);

/// 所有确认框与全屏预览共用开合节奏，保留 Navigator 的返回值、遮罩与焦点管理。
Future<T?> showRemoteDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(
  context: context,
  animationStyle: RemoteMotion.style(context),
  builder: builder,
);

/// 面板的标题与底部按钮固定，只有字段区滚动，短屏键盘不会遮挡保存操作。
class RemoteFormSheet extends StatelessWidget {
  const RemoteFormSheet({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
  });
  final Widget title;
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DefaultTextStyle(
          style: Theme.of(context).textTheme.titleLarge!,
          child: title,
        ),
        const SizedBox(height: 20),
        Flexible(child: content),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          runSpacing: 8,
          children: actions,
        ),
      ],
    ),
  );
}
