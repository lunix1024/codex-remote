import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'api.dart';
import 'connection_store.dart';
import 'workbench.dart';

bool get supportsConnectionScan =>
    defaultTargetPlatform != TargetPlatform.windows;

/// 首次连接、主机管理和失效更新共用同一个扫码流程。
/// 页面只把验证成功的连接交给工作台，不把二维码原文放入提示、日志或普通偏好。
Future<bool?> showScanConnection(
  BuildContext context,
  Workbench workbench, {
  String? replacingAddress,
}) => Navigator.of(context).push<bool>(
  MaterialPageRoute(
    builder: (_) => ConnectionScanPage(
      workbench: workbench,
      replacingAddress: replacingAddress,
    ),
  ),
);

/// 相机识别与连接状态分开管理，识别到一个结果就移除相机并释放资源，
/// 从而避免重复帧触发登录。相机边界可替换，桌面测试无需访问真实摄像头。
class ConnectionScanPage extends StatefulWidget {
  const ConnectionScanPage({
    super.key,
    required this.workbench,
    this.replacingAddress,
    this.cameraBuilder,
  });
  final Workbench workbench;
  final String? replacingAddress;
  final Widget Function(ValueChanged<String> onDetect)? cameraBuilder;

  @override
  State<ConnectionScanPage> createState() => _ConnectionScanPageState();
}

class _ConnectionScanPageState extends State<ConnectionScanPage> {
  ConnectionCredentials? candidate;
  String error = '';
  bool busy = false;

  /// 沿用粘贴链接的严格解析规则，只接受带有唯一非空 Token 的服务根链接。
  /// 相机返回的普通网址或其他二维码只显示提示，不打开浏览器、不提交网络请求。
  Future<void> detect(String raw) async {
    if (candidate != null || error.isNotEmpty || busy) return;
    try {
      final parsed = connectionInput(raw);
      if (parsed.token == null) {
        throw ApiException('请扫描电脑上 Codex Remote 的连接二维码。');
      }
      final address = parsed.address.toString();
      final existing = widget.workbench.hosts
          .where((host) => host.address == (widget.replacingAddress ?? address))
          .firstOrNull;
      setState(() {
        candidate = ConnectionCredentials(
          address,
          parsed.token!,
          name: existing?.name ?? '',
        );
      });
      // 先锁定识别结果再返回，重复帧不能继续 pop 下层的管理面板或其他页面。
      // 重扫当前同一组凭据不重建 SSE；更新另一条旧地址时仍走正式合并流程。
      if (widget.workbench.ready &&
          widget.workbench.address == address &&
          widget.workbench.rememberedToken == parsed.token &&
          (widget.replacingAddress == null ||
              widget.replacingAddress == address)) {
        if (mounted) Navigator.pop(context, true);
        return;
      }
      // 未连接时直接登录；已经在另一台主机工作时，先展示目标并由用户选择切换。
      if (!widget.workbench.ready || widget.workbench.address == address) {
        await connect();
      }
    } catch (e) {
      if (mounted) {
        setState(
          () =>
              error = e is ApiException ? e.message : '二维码无法识别，请重新扫描电脑上的连接二维码。',
        );
      }
    }
  }

  Future<void> connect() async {
    if (busy || candidate == null) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await widget.workbench.connectHost(
        candidate!,
        replacingAddress: widget.replacingAddress,
        useHostName: true,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        // 工作台已经接入目标但安全存储失败时，连接仍然有效；回到工作区显示
        // 工作台保留的“无法保存”提示，不让用户误以为扫码失败而重复登录。
        if (widget.workbench.ready &&
            widget.workbench.address == candidate!.address &&
            widget.workbench.rememberedToken == candidate!.token &&
            widget.workbench.notice.isNotEmpty) {
          Navigator.pop(context, true);
          return;
        }
        setState(
          () => error = e is ApiException ? e.message : '连接失败，请检查手机与电脑的网络后重试。',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scanning = candidate == null && error.isEmpty;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('扫码添加'),
          automaticallyImplyLeading: !busy,
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: scanning
                    ? (widget.cameraBuilder?.call(
                            (raw) => unawaited(detect(raw)),
                          ) ??
                          _ConnectionCamera(
                            onDetect: (raw) => unawaited(detect(raw)),
                          ))
                    : Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (busy)
                                const CircularProgressIndicator()
                              else
                                Icon(
                                  error.isEmpty
                                      ? Icons.computer
                                      : Icons.error_outline,
                                  size: 48,
                                ),
                              const SizedBox(height: 20),
                              Text(
                                busy
                                    ? '正在连接主机…'
                                    : (error.isEmpty ? '连接到这台主机？' : error),
                                textAlign: TextAlign.center,
                              ),
                              if (candidate != null) ...[
                                const SizedBox(height: 12),
                                Text(
                                  candidate!.address,
                                  textAlign: TextAlign.center,
                                ),
                              ],
                              const SizedBox(height: 24),
                              if (candidate != null)
                                FilledButton(
                                  onPressed: busy ? null : connect,
                                  child: Text(
                                    error.isNotEmpty ? '重试连接' : '连接并切换',
                                  ),
                                ),
                              TextButton.icon(
                                onPressed: busy
                                    ? null
                                    : () => setState(() {
                                        candidate = null;
                                        error = '';
                                      }),
                                icon: const Icon(Icons.qr_code_scanner),
                                label: const Text('重新扫码'),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('在电脑的“连接手机”区域显示二维码，手机与电脑需通过局域网或 VPN 互通。'),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => Navigator.pop(context, false),
                      child: const Text('返回手动连接'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 仅扫码页面持有相机。插件负责权限请求，页面负责外部控制器的前后台暂停；
/// 路由离开时销毁控制器，不让已识别页面或后台页面继续占用相机。
/// Android 使用随包提供的识别模型，首次运行无需在线下载识别资源。
class _ConnectionCamera extends StatefulWidget {
  const _ConnectionCamera({required this.onDetect});
  final ValueChanged<String> onDetect;
  @override
  State<_ConnectionCamera> createState() => _ConnectionCameraState();
}

class _ConnectionCameraState extends State<_ConnectionCamera>
    with WidgetsBindingObserver {
  final controller = MobileScannerController(formats: [BarcodeFormat.qrCode]);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 权限弹窗也会触发生命周期切换；初始化尚未完成时不并发启动相机。
    // 使用外部 controller 时插件不会替调用方注册 observer，必须在此自行管理。
    if (!controller.value.hasCameraPermission) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(
        controller.start().catchError((Object _) {
          // 权限或设备错误由相机视图就地展示，保留重试和手动连接入口。
        }),
      );
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(controller.stop());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MobileScanner(
    controller: controller,
    tapToFocus: true,
    onDetect: (capture) {
      final raw = capture.barcodes
          .map((barcode) => barcode.rawValue)
          .nonNulls
          .firstOrNull;
      if (raw != null) widget.onDetect(raw);
    },
    errorBuilder: (context, error) => Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.no_photography_outlined, size: 48),
            const SizedBox(height: 16),
            Text(
              error.errorCode == MobileScannerErrorCode.permissionDenied
                  ? '需要相机权限才能扫描二维码。可在系统设置中允许，也可以返回手动连接。'
                  : '相机暂时不可用，请检查相机是否被占用，或返回手动连接。',
              textAlign: TextAlign.center,
            ),
            if (error.errorCode == MobileScannerErrorCode.permissionDenied)
              TextButton(
                onPressed: () async {
                  try {
                    await const MethodChannel('dev.codexremote/connection')
                        .invokeMethod<void>('openAppSettings');
                  } on PlatformException {
                    // 系统设置无法打开时仍可通过底部入口返回，不把平台错误暴露给用户。
                  }
                },
                child: const Text('打开权限设置'),
              ),
            TextButton(
              onPressed: () async {
                try {
                  await controller.start();
                } on MobileScannerException {
                  // 控制器会把最新权限或相机错误交回 errorBuilder，保留恢复入口。
                }
              },
              child: const Text('重试相机'),
            ),
          ],
        ),
      ),
    ),
  );
}
