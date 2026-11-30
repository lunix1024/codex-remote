package dev.codexremote.codex_remote

import io.flutter.embedding.android.FlutterActivity

// 安卓入口只承载 Flutter 页面，网络及业务状态在 Dart 层实现，避免重复维护两套客户端逻辑。
class MainActivity : FlutterActivity()
