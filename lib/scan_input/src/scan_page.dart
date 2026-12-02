import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import 'code_list_store.dart';
import 'scan_config_page.dart';
import 'scan_feedback.dart';
import 'scan_input_store.dart';

/// 摄像头扫码页（黑箱内部）。
///
/// 对外由 scan_input.dart 的 openScanInput() 打开，确定后 pop 返回 List<String>。
/// - 扫码个数 = 1：扫到第一个即自动 pop 返回一行；
/// - 其它：点「确定」返回已扫的多行。
/// 黑白名单在扫码即时拦截，不再弹确认页。
class ScanPage extends StatefulWidget {
  const ScanPage({
    super.key,
    required this.store,
    required this.codeLists,
  });

  final ScanInputStore store;
  final CodeListStore codeLists;

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  ScanInputStore get _cfg => widget.store;
  CodeListStore get _lists => widget.codeLists;

  MobileScannerController? _controller;
  bool _cameraOk = false;
  String? _cameraError;

  final List<String> _codes = <String>[];
  bool _manualArmed = false;
  bool _paused = false;
  bool _cameraSuspended = false;
  bool _throttling = false;
  bool _torchOn = true;

  String? _hint;
  Timer? _hintTimer;

  /// 是否已经自动返回过（个数=1 时防止重复 pop）。
  bool _autoReturned = false;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    final status = await Permission.camera.request();
    if (!status.isGranted) {
      if (mounted) {
        setState(() => _cameraError =
            '相机权限未授权，无法扫码。\n请在系统设置 → 应用权限里允许「相机」。');
      }
      return;
    }
    // controller 必须先绑定到 MobileScanner 组件再 start，否则抛 controllerNotAttached。
    final ctl = MobileScannerController(
      autoStart: true,
      torchEnabled: true,
      detectionSpeed: DetectionSpeed.normal,
      facing: CameraFacing.back,
    );
    if (!mounted) {
      await ctl.dispose();
      return;
    }
    setState(() {
      _controller = ctl;
      _cameraOk = true;
      _torchOn = true;
      _manualArmed = _cfg.autoScan;
    });
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  void _showHint(String msg) {
    setState(() => _hint = msg);
    _hintTimer?.cancel();
    _hintTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _hint = null);
    });
  }

  void _onDetect(BarcodeCapture capture) {
    if (_paused || _autoReturned) return;
    if (!_cfg.autoScan && !_manualArmed) return;
    if (_throttling) return;

    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.trim().isEmpty) continue;
      _handleCode(raw);
      break;
    }
  }

  void _handleCode(String raw) {
    final transformed = _cfg.transform(raw);

    // 1) 前缀过滤
    if (!_cfg.passesFilter(raw) || transformed.isEmpty) {
      ScanFeedback.vibrate();
      _showHint('「${_clip(raw)}」不符合前缀过滤（${_cfg.prefixFilter}…），已忽略');
      return;
    }

    // 2) 黑白名单即时拦截（黑名单优先）
    final reason = _lists.blockReasonFor(transformed);
    if (reason != null) {
      ScanFeedback.vibrate();
      _showHint('「${_clip(transformed)}」被拦截：$reason');
      return;
    }

    // 3) 防止重复
    if (_cfg.preventDuplicate && _codes.contains(transformed)) {
      ScanFeedback.vibrate();
      _showHint('重复扫码：${_clip(transformed)}（已扫过，不重复加入）');
      return;
    }

    // 4) 个数上限
    if (_cfg.scanCount > 0 && _codes.length >= _cfg.scanCount) {
      ScanFeedback.vibrate();
      _showHint('已达扫码个数上限 ${_cfg.scanCount} 个（可在「配置」里调整）');
      return;
    }

    setState(() => _codes.add(transformed));
    ScanFeedback.success();

    // ★ 个数 = 1：扫到第一个立即自动返回一行数据，不弹确定。
    if (_cfg.scanCount == 1) {
      _autoReturned = true;
      ScanFeedback.success();
      Navigator.of(context).pop(List<String>.of(_codes));
      return;
    }

    if (_cfg.autoScan) {
      _throttling = true;
      Timer(Duration(milliseconds: _cfg.intervalMs), () => _throttling = false);
    } else {
      setState(() => _manualArmed = false);
    }
  }

  String _clip(String s, [int max = 24]) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  void _showCodeActions(int index) {
    final code = _codes[index];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          code,
          style: const TextStyle(
              fontFamily: 'monospace', fontWeight: FontWeight.w600, fontSize: 15),
          textAlign: TextAlign.center,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.content_copy),
              title: const Text('复制这条'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: code));
                Navigator.of(ctx).pop();
                _showHint('已复制：${_clip(code)}');
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('删除这条'),
              onTap: () {
                Navigator.of(ctx).pop();
                setState(() => _codes.removeAt(index));
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_all),
              title: Text('复制全部（${_codes.length} 条）'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: _codes.join('\n')));
                Navigator.of(ctx).pop();
                _showHint('已复制全部 ${_codes.length} 条');
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_sweep),
              title: const Text('清空全部'),
              onTap: () {
                Navigator.of(ctx).pop();
                setState(_codes.clear);
                _showHint('已清空全部');
              },
            ),
          ],
        ),
      ),
    );
  }

  void _confirm() {
    if (_codes.isEmpty) {
      ScanFeedback.vibrate();
      _showHint('还没有扫到任何码');
      return;
    }
    Navigator.of(context).pop(List<String>.of(_codes));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black.withValues(alpha: 0.45),
        foregroundColor: Colors.white,
        title: Text(
          '扫码输入（已扫 ${_codes.length}'
          '${_cfg.scanCount > 0 ? ' / ${_cfg.scanCount}' : ''}）',
          style: const TextStyle(fontSize: 16),
        ),
        actions: [
          IconButton(
            tooltip: _torchOn ? '关闭补光灯' : '打开补光灯',
            icon: Icon(
              _torchOn ? Icons.flashlight_on : Icons.flashlight_off,
              color: _torchOn ? Colors.amberAccent : Colors.white54,
            ),
            onPressed: _cameraOk
                ? () async {
                    try {
                      await _controller?.toggleTorch();
                    } catch (_) {}
                    if (mounted) setState(() => _torchOn = !_torchOn);
                  }
                : null,
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_cameraSuspended)
            const SizedBox.shrink()
          else if (_cameraOk && _controller != null)
            MobileScanner(
              controller: _controller,
              onDetect: _onDetect,
              errorBuilder: (ctx, err) => _CameraErrorView(
                message: '相机启动失败（$err）\n\n'
                    '1. 退出本页重新进入\n'
                    '2. 检查相机是否被其它 App 占用\n'
                    '3. 系统设置里确认相机权限已允许',
              ),
            )
          else if (_cameraError != null)
            _CameraErrorView(message: _cameraError!)
          else
            const Center(child: CircularProgressIndicator(color: Colors.white)),

          const Center(
            child: SizedBox(width: 260, height: 260, child: _Reticle()),
          ),

          if (_hint != null)
            Positioned(
              top: 8,
              left: 16,
              right: 16,
              child: IgnorePointer(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _hint!,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 13, height: 1.3),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),

          Positioned(
            top: _hint != null ? 60 : 12,
            left: 16,
            right: 16,
            child: _ScannedListPanel(codes: _codes, onTap: _showCodeActions),
          ),

          if (_cameraOk && !_cfg.autoScan && !_manualArmed)
            Positioned(
              bottom: 108,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Text('点击下方「扫一扫」主动识别一次',
                        style: TextStyle(color: Colors.white70, fontSize: 13)),
                  ),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: const BoxDecoration(color: Colors.black),
          child: Row(
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('配置'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.4)),
                ),
                onPressed: () async {
                  setState(() {
                    _paused = true;
                    _cameraSuspended = true;
                  });
                  try {
                    await _controller?.stop();
                  } catch (e) {
                    debugPrint('[扫码模块] 暂停相机失败（忽略）：$e');
                  }
                  if (!mounted || !context.mounted) return;
                  await Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => ScanConfigPage(
                          store: _cfg, codeLists: _lists),
                    ),
                  );
                  if (!mounted) return;
                  setState(() {
                    _paused = false;
                    _cameraSuspended = false;
                    _manualArmed = _cfg.autoScan;
                  });
                },
              ),
              const Spacer(),
              if (!_cfg.autoScan)
                FilledButton.icon(
                  icon: Icon(
                    _manualArmed
                        ? Icons.center_focus_strong
                        : Icons.qr_code_scanner,
                    size: 20,
                  ),
                  label: Text(_manualArmed ? '识别中…' : '扫一扫'),
                  onPressed: () => setState(() => _manualArmed = true),
                ),
              const Spacer(),
              FilledButton.icon(
                icon: const Icon(Icons.check, size: 20),
                label: Text(_codes.isEmpty ? '确定' : '确定(${_codes.length})'),
                style: FilledButton.styleFrom(
                  backgroundColor: _codes.isEmpty ? cs.outline : cs.primary,
                ),
                onPressed: _confirm,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -------------------- 十字瞄准架 --------------------

class _Reticle extends StatelessWidget {
  const _Reticle();

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _ReticlePainter());
}

class _ReticlePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w / 2;
    final cross = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(cx, h * 0.08), Offset(cx, h * 0.38), cross);
    canvas.drawLine(Offset(cx, h * 0.62), Offset(cx, h * 0.92), cross);
    canvas.drawLine(Offset(w * 0.08, h / 2), Offset(w * 0.38, h / 2), cross);
    canvas.drawLine(Offset(w * 0.62, h / 2), Offset(w * 0.92, h / 2), cross);
    canvas.drawCircle(Offset(cx, h / 2), 2.5, Paint()..color = Colors.white);

    const len = 26.0;
    final corners = Paint()
      ..color = Colors.white.withValues(alpha: 0.9)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(0, 0), Offset(len, 0), corners);
    canvas.drawLine(const Offset(0, 0), Offset(0, len), corners);
    canvas.drawLine(Offset(w, 0), Offset(w - len, 0), corners);
    canvas.drawLine(Offset(w, 0), Offset(w, len), corners);
    canvas.drawLine(Offset(0, h), Offset(len, h), corners);
    canvas.drawLine(Offset(0, h), Offset(0, h - len), corners);
    canvas.drawLine(Offset(w, h), Offset(w - len, h), corners);
    canvas.drawLine(Offset(w, h), Offset(w, h - len), corners);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _CameraErrorView extends StatelessWidget {
  const _CameraErrorView({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.no_photography, size: 56, color: Colors.white38),
            const SizedBox(height: 16),
            Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, height: 1.5)),
          ],
        ),
      ),
    );
  }
}

class _ScannedListPanel extends StatelessWidget {
  const _ScannedListPanel({required this.codes, required this.onTap});
  final List<String> codes;
  final void Function(int index) onTap;

  @override
  Widget build(BuildContext context) {
    if (codes.isEmpty) {
      return Align(
        alignment: Alignment.topCenter,
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Text(
              '二维码 / 条码对准中央十字架\n扫到的码会显示在这里（一行一条）',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.5),
            ),
          ),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Text('已扫 ${codes.length} 个（长按某条可复制 / 删除）',
                style: const TextStyle(color: Colors.white60, fontSize: 12)),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 6),
              itemExtent: 40,
              itemCount: codes.length,
              itemBuilder: (ctx, i) {
                return InkWell(
                  onTap: () => onTap(i),
                  onLongPress: () => onTap(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Text('${i + 1}',
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.5),
                                fontSize: 12)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            codes[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white,
                                fontFamily: 'monospace',
                                fontSize: 14,
                                letterSpacing: 1),
                          ),
                        ),
                        const Icon(Icons.more_vert,
                            size: 16, color: Colors.white38),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
