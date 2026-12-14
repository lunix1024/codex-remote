import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../motion/remote_motion.dart';

/// 与原型共用的色板。背景、正文、按钮和状态独立取色，深色模式不会反转像素插画。
abstract final class RemoteTheme {
  static const primary = Color(0xff6047e7);
  static const action = Color(0xff6651ef);
  static const readingWidth = 720.0;
  static const press = RemoteMotion.press;
  static const quick = RemoteMotion.quick;
  static const structural = RemoteMotion.structural;

  // 明确指定简体中文回退字体，避免 Windows 在同一行中混用不同地区的汉字字形。
  static const _chinese = ['Microsoft YaHei UI', 'Microsoft YaHei'];
  static bool get isWindows => defaultTargetPlatform == TargetPlatform.windows;
  static FontWeight get emphasis =>
      isWindows ? FontWeight.w600 : FontWeight.w700;

  // 等宽字体通常不包含完整的中文字符集。代码区也使用正文的中文回退顺序，
  // 这样文件名和命令输出里的汉字不会切换到系统自动匹配的其他字形。
  static TextStyle code(double size, {Color? color, double? height}) =>
      TextStyle(
        fontFamily: isWindows ? 'Cascadia Mono' : 'monospace',
        fontFamilyFallback: isWindows ? const ['Consolas', ..._chinese] : null,
        letterSpacing: isWindows ? 0 : null,
        fontSize: size,
        color: color,
        height: height,
      );

  static TextTheme _windowsText(TextTheme text) {
    // 只调整字重和字距，保留各级标题原来的字号、行高与用户的字体缩放。
    TextStyle? body(TextStyle? style) =>
        style?.copyWith(fontWeight: FontWeight.w400, letterSpacing: 0);
    TextStyle? title(TextStyle? style) =>
        style?.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0);
    return text.copyWith(
      bodyLarge: body(text.bodyLarge),
      bodyMedium: body(text.bodyMedium),
      bodySmall: body(text.bodySmall),
      titleLarge: title(text.titleLarge),
      titleMedium: title(text.titleMedium),
      titleSmall: title(text.titleSmall),
      headlineLarge: title(text.headlineLarge),
      headlineMedium: title(text.headlineMedium),
      headlineSmall: title(text.headlineSmall),
    );
  }

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;
  static Color success(BuildContext context) =>
      isDark(context) ? const Color(0xff68e3b4) : const Color(0xff087856);
  static Color successTint(BuildContext context) =>
      isDark(context) ? const Color(0xff153c36) : const Color(0xffe3f8f0);
  static Color warning(BuildContext context) =>
      isDark(context) ? const Color(0xffffc57f) : const Color(0xffaf5909);
  static Color info(BuildContext context) =>
      isDark(context) ? const Color(0xff91c3ff) : const Color(0xff2760bc);
  static Duration motion(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

  static ThemeData build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final paper = dark ? const Color(0xff1a1a23) : Colors.white;
    final fill = dark ? const Color(0xff242530) : const Color(0xfff6f6fa);
    final border = dark ? const Color(0xff414150) : const Color(0xffdedee9);
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: brightness,
        ).copyWith(
          surface: paper,
          surfaceContainerLow: fill,
          surfaceContainer: fill,
          onSurface: dark ? const Color(0xfff5f4fe) : const Color(0xff1a1a28),
          onSurfaceVariant: dark
              ? const Color(0xffaaaabc)
              : const Color(0xff6c6e80),
          primary: dark ? const Color(0xffb2a1ff) : primary,
          secondaryContainer: dark
              ? const Color(0xff302a50)
              : const Color(0xfff0edff),
          onSecondaryContainer: dark
              ? const Color(0xfff5f4fe)
              : const Color(0xff272737),
          outlineVariant: border,
          error: dark ? const Color(0xffff9ca9) : const Color(0xffbb3a50),
        );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: border),
    );
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(15),
    );
    final base = ThemeData(
      brightness: brightness,
      fontFamily: isWindows ? 'Segoe UI' : null,
      fontFamilyFallback: isWindows ? _chinese : null,
    ).textTheme;
    final text = (isWindows ? _windowsText(base) : base).apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamilyFallback: isWindows ? _chinese : null,
      scaffoldBackgroundColor: paper,
      dividerColor: border,
      textTheme: text,
      appBarTheme: AppBarTheme(
        backgroundColor: paper,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleTextStyle: text.titleMedium?.copyWith(
          color: scheme.onSurface,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
      ),
      cardTheme: CardThemeData(
        color: paper,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 6),
        shape: shape,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: paper,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: paper,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
      ),
      listTileTheme: ListTileThemeData(
        shape: buttonShape,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: fill,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: border),
        ),
        alignLabelWithHint: true,
      ),
      // 深色模式的浅紫用于文字与图标，实心主按钮独立采用深紫底白字以保留对比度。
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: dark ? const Color(0xff7255ed) : action,
          foregroundColor: Colors.white,
          minimumSize: const Size(48, 50),
          shape: buttonShape,
        ).copyWith(foregroundBuilder: RemoteMotion.buttonFeedback),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: buttonShape,
          minimumSize: const Size(48, 48),
          side: BorderSide(color: border),
        ).copyWith(foregroundBuilder: RemoteMotion.buttonFeedback),
      ),
      textButtonTheme: const TextButtonThemeData(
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

/// 弹层与路由共用不透明底色，不在消息流或页面切换时重复采样背景。
class RemoteBackdrop extends StatelessWidget {
  const RemoteBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    // 首页和对话页使用自绘标题，不能依赖 AppBar 自动设置状态栏图标颜色。
    // 外观可独立于系统设置，顶端天空和底部导航上的系统图标也要跟随应用切换。
    final overlay = RemoteTheme.isDark(context)
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    final surface = Theme.of(context).colorScheme.surface;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: surface,
        systemNavigationBarIconBrightness: overlay.statusBarIconBrightness,
      ),
      child: ColoredBox(color: surface, child: child),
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
