import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import '../data/code_list_store.dart';
import '../data/scan_input_store.dart';
import '../util/a4_log.dart';
import '../util/scan_feedback.dart';
import 'code_list_editor_page.dart';

export '../data/scan_input_store.dart' show ScanInputStore;

/// ═══════════════════════════════════════════════════════════════════
/// 相机扫码输入页（② 容器「扫码输入」按钮进入）
///
/// 界面（自上而下）：
/// - 顶部半透明面板：已扫出的 SM 码一行一条，最多显示 6 条、可滚动；
///   长按某一条 → 复制这条 / 删除这条 / 复制全部 / 清空全部；
/// - 屏幕正中：十字瞄准架（二维码/条码对准十字架识别最准）；
/// - 右上角：LED 手电筒开关（**进入页面默认打开**，暗处补光）；
/// - 底部一栏：左「配置」・中「扫一扫」・右「确定」。
///
/// 扫描逻辑：
/// - 自动扫描开（默认）：进入即连续识别，扫到一台后停 [ScanInputStore.intervalMs]
///   毫秒继续下一台，全程不用按按钮；
/// - 自动扫描关：按一次「扫一扫」主动识别一次，识别到自动停下；
/// - 防止重复开（默认）：重复的码只震动提醒，不重复加入；
/// - 扫码成功：响一声 + 震动；重复 / 不符合前缀过滤 / 超个数：只震动；
/// - 点「确定」：若启用了黑名单 / 白名单，先进确认页逐条标明
///   哪些被拦截，再点确认才推回 ② 容器的扫码输入框。
/// ═══════════════════════════════════════════════════════════════════
class CameraScanPage extends StatefulWidget {
  const CameraScanPage({
    super.key,
    required this.store,
    this.codeLists,
  });

  /// 扫码配置（按系列持久化，进入时自动恢复上次设置）。
  final ScanInputStore store;

  /// 黑白名单仓库（传入且任一启用时，「确定」先进黑白名单确认页）。
  final CodeListStore? codeLists;

  @override
  State<CameraScanPage> createState() => _CameraScanPageState();
}

class _CameraScanPageState extends State<CameraScanPage> {
  ScanInputStore get _cfg => widget.store;

  MobileScannerController? _controller;
  bool _cameraOk = false;
  String? _cameraError;

  /// 已扫出的 SM 码（有序去重视 pendingDuplicate 配置，LinkedHashSet 保序）。
  final List<String> _codes = <String>[];

  /// 手动模式下的「一次识别许可」：按「扫一扫」置 true，识别到即收回。
  bool _manualArmed = false;

  /// 打开「扫码配置」页时暂停识别：相机在下一层还在跑，
  /// 不暂停的话在配置页里会一直震个不停。返回后恢复。
  bool _paused = false;

  /// 打开「扫码配置」页期间把相机组件从树上摘掉（停止出图）。
  /// 静态页面叠在相机 Texture 上时出现「白屏 + 点击无反应」的渲染卡死，
  /// 先停相机再进配置页可彻底避开，同时也省电。
  bool _cameraSuspended = false;

  /// 间隔节流：自动模式下扫到一台后停 intervalMs 再放行下一次识别。
  bool _throttling = false;

  bool _torchOn = true;

  /// 顶部提示条（重复 / 被过滤 / 超限），1.6 秒后自动消失。
  String? _hint;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    // 相机运行时权限（未授权时给用户明确的界面提示，不黑屏卡死）
    final status = await Permission.camera.request();
    if (!status.isGranted) {
      if (mounted) {
        setState(() => _cameraError =
            '相机权限未授权，无法扫码。\n请在系统设置 → 应用权限里允许「相机」。');
      }
      return;
    }
    // ⚠️ 关键：controller 必须先绑定到 MobileScanner 组件，再由组件内部 start()。
    // 之前在外面先 await ctl.start() 会抛 controllerNotAttached
    // （The MobileScannerController has not been attached to MobileScanner）。
    // 这里用 autoStart（默认 true），setState 让 MobileScanner 挂载后自动开相机。
    final ctl = MobileScannerController(
      autoStart: true,
      torchEnabled: true, // LED 灯默认打开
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
      _manualArmed = _cfg.autoScan; // 手动模式下进入页面先待命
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

  // -------------------- 识别回调 --------------------

  void _onDetect(BarcodeCapture capture) {
    // 配置页打开期间不识别（相机在下一层仍在跑，忽略即可）
    if (_paused) return;
    // 手动模式下没有「识别许可」时不处理；自动模式持续识别（节流见 _throttling）
    if (!_cfg.autoScan && !_manualArmed) return;
    if (_throttling) return;

    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.trim().isEmpty) continue;
      _handleCode(raw);
      break; // 一次回调只处理一个码
    }
  }

  void _handleCode(String raw) {
    final transformed = _cfg.transform(raw);

    // 1) 前缀过滤：不符合只震动
    if (!_cfg.passesFilter(raw) || transformed.isEmpty) {
      ScanFeedback.vibrate();
      _showHint('「${_clip(raw)}」不符合前缀过滤（${_cfg.prefixFilter}…），已忽略');
      return;
    }

    // 2) 防止重复：重复只震动
    if (_cfg.preventDuplicate && _codes.contains(transformed)) {
      ScanFeedback.vibrate();
      _showHint('重复扫码：${_clip(transformed)}（已扫过，不重复加入）');
      return;
    }

    // 3) 扫码个数上限
    if (_cfg.scanCount > 0 && _codes.length >= _cfg.scanCount) {
      ScanFeedback.vibrate();
      _showHint('已达扫码个数上限 ${_cfg.scanCount} 个（可在「配置」里调整）');
      return;
    }

    setState(() => _codes.add(transformed));
    ScanFeedback.success(); // 响一声 + 震动

    if (_cfg.autoScan) {
      // 连续扫描：停 intervalMs 再继续，给码挪开的时间
      _throttling = true;
      Timer(Duration(milliseconds: _cfg.intervalMs), () {
        _throttling = false;
      });
    } else {
      // 手动模式：识别到一台即停，等下一次「扫一扫」
      setState(() => _manualArmed = false);
    }
  }

  String _clip(String s, [int max = 24]) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  // -------------------- 列表长按操作 --------------------

  void _showCodeActions(int index) {
    final code = _codes[index];
    // 用普通对话框（不用底部弹层：弹层在相机页上可能只变暗不显示内容）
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

  // -------------------- 确定 / 取消 --------------------

  Future<void> _confirm() async {
    if (_codes.isEmpty) {
      ScanFeedback.vibrate();
      _showHint('还没有扫到任何 SM 码');
      return;
    }
    final lists = widget.codeLists;

    final List<String>? result;
    if (lists != null &&
        (lists.blacklistEnabled || lists.whitelistEnabled)) {
      // 黑白名单确认页：逐条标明哪些会被拦截，再点确认才推送
      result = await Navigator.of(context).push<List<String>>(
        MaterialPageRoute(
          builder: (_) => ScanReviewPage(codes: List.of(_codes), lists: lists),
        ),
      );
    } else {
      result = List.of(_codes);
    }
    if (result == null) return; // 在确认页取消，回到扫码页继续
    if (!mounted) return;
    Navigator.of(context).pop(result);
  }

  // -------------------- build --------------------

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
          // LED 手电筒开关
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
                    } catch (_) {
                      // 相机还没启动完就点灯，忽略这一次，下次再点即可
                    }
                    if (mounted) setState(() => _torchOn = !_torchOn);
                  }
                : null,
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // ---- 相机预览 ----
          if (_cameraSuspended)
            // 进配置页时相机已停用（避免静态页面叠在相机画面上的渲染卡死）
            const SizedBox.shrink()
          else if (_cameraOk && _controller != null)
            MobileScanner(
              controller: _controller,
              onDetect: _onDetect,
              // 相机打不开时把真实错误码显示出来（不再黑屏）
              errorBuilder: (ctx, err) => _CameraErrorView(
                message: '相机启动失败（$err）\n\n'
                    '排查顺序：\n'
                    '1. 退出本页重新进入（让相机重新初始化）\n'
                    '2. 检查系统里相机是否被其它 App 占用（相机 / 微信视频等）\n'
                    '3. 系统设置 → 应用 → 本 App → 权限 → 相机 是否允许',
              ),
            )
          else if (_cameraError != null)
            _CameraErrorView(message: _cameraError!)
          else
            const Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),

          // ---- 十字瞄准架（屏幕正中，半透明）----
          const Center(
            child: SizedBox(
              width: 260,
              height: 260,
              child: _Reticle(),
            ),
          ),

          // ---- 顶部提示条 ----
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

          // ---- 顶部已扫列表（半透明，最多 6 条滚动）----
          Positioned(
            top: _hint != null ? 60 : 12,
            left: 16,
            right: 16,
            child: _ScannedListPanel(
              codes: _codes,
              onTap: _showCodeActions,
            ),
          ),

          // ---- 手动模式待命提示 ----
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
                    child: const Text(
                      '点击下方「扫一扫」主动识别一次',
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      // ---- 底部一栏：配置 ・ 扫一扫 ・ 确定 ----
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: const BoxDecoration(color: Colors.black),
          child: Row(
            children: [
              // 左：配置
              OutlinedButton.icon(
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('配置'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.4)),
                ),
                onPressed: () async {
                  A4Log.stage('打开扫码配置页（先停相机）');
                  // 配置期间：暂停识别 + 摘掉相机组件，双重规避白屏/震动
                  setState(() {
                    _paused = true;
                    _cameraSuspended = true;
                  });
                  try {
                    await _controller?.stop();
                  } catch (e) {
                    A4Log.stage('暂停相机失败（忽略）：$e');
                  }
                  if (!mounted) return;
                  await Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => ScanConfigPage(
                        store: _cfg,
                        codeLists: widget.codeLists,
                      ),
                    ),
                  );
                  if (!mounted) return;
                  // 返回扫码页：重新插入 MobileScanner（autoStart 自动重启相机）
                  setState(() {
                    _paused = false;
                    _cameraSuspended = false;
                    _manualArmed = _cfg.autoScan;
                  });
                  A4Log.stage('已返回扫码页，相机恢复');
                },
              ),
              const Spacer(),
              // 中：扫一扫（自动扫描开 = 持续识别，不需要按；关 = 每按一次识别一次）
              if (!_cfg.autoScan)
                FilledButton.icon(
                  icon: Icon(
                    _manualArmed ? Icons.center_focus_strong : Icons.qr_code_scanner,
                    size: 20,
                  ),
                  label: Text(_manualArmed ? '识别中…' : '扫一扫'),
                  onPressed: () => setState(() => _manualArmed = true),
                ),
              const Spacer(),
              // 右：确定
              FilledButton.icon(
                icon: const Icon(Icons.check, size: 20),
                label: Text(
                  _codes.isEmpty ? '确定' : '确定(${_codes.length})',
                ),
                style: FilledButton.styleFrom(
                  backgroundColor:
                      _codes.isEmpty ? cs.outline : cs.primary,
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
  Widget build(BuildContext context) {
    return CustomPaint(painter: _ReticlePainter());
  }
}

class _ReticlePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w / 2;

    // 十字架（贯穿框体）
    final cross = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(cx, h * 0.08), Offset(cx, h * 0.38), cross);
    canvas.drawLine(Offset(cx, h * 0.62), Offset(cx, h * 0.92), cross);
    canvas.drawLine(Offset(w * 0.08, h / 2), Offset(w * 0.38, h / 2), cross);
    canvas.drawLine(Offset(w * 0.62, h / 2), Offset(w * 0.92, h / 2), cross);
    // 中心点
    canvas.drawCircle(Offset(cx, h / 2), 2.5, Paint()..color = Colors.white);

    // 四角框线（提示取景范围）
    const len = 26.0;
    final corners = Paint()
      ..color = Colors.white.withValues(alpha: 0.9)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    // 左上
    canvas.drawLine(const Offset(0, 0), Offset(len, 0), corners);
    canvas.drawLine(const Offset(0, 0), Offset(0, len), corners);
    // 右上
    canvas.drawLine(Offset(w, 0), Offset(w - len, 0), corners);
    canvas.drawLine(Offset(w, 0), Offset(w, len), corners);
    // 左下
    canvas.drawLine(Offset(0, h), Offset(len, h), corners);
    canvas.drawLine(Offset(0, h), Offset(0, h - len), corners);
    // 右下
    canvas.drawLine(Offset(w, h), Offset(w - len, h), corners);
    canvas.drawLine(Offset(w, h), Offset(w, h - len), corners);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// -------------------- 相机错误视图 --------------------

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
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

// -------------------- 顶部已扫列表面板 --------------------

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
              '二维码 / 条码对准中央十字架\n'
              '扫到的 SM 码会显示在这里（一行一条）',
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Colors.white70, fontSize: 13, height: 1.5),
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
            child: Text(
              '已扫 ${codes.length} 个（长按某条可复制 / 删除）',
              style: const TextStyle(
                  color: Colors.white60, fontSize: 12),
            ),
          ),
          // 最多显示 6 条，超出滚动；行高固定 40，6 行 = 240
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
                        Text(
                          '${i + 1}',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.5),
                            fontSize: 12,
                          ),
                        ),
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
                              letterSpacing: 1,
                            ),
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

// -------------------- 扫码配置页（左下角「配置」进入，整屏）--------------------

class ScanConfigPage extends StatefulWidget {
  const ScanConfigPage({super.key, required this.store, this.codeLists});

  final ScanInputStore store;

  /// 黑白名单仓库（传入才显示「黑白名单」配置段）。
  final CodeListStore? codeLists;

  @override
  State<ScanConfigPage> createState() => _ScanConfigPageState();
}

class _ScanConfigPageState extends State<ScanConfigPage> {
  ScanInputStore get s => widget.store;
  CodeListStore? get l => widget.codeLists;

  // 每个输入框一个一次性控制器：内容只在打开页面时读一次，
  // 用户修改直接写回存储，**不用 AnimatedBuilder 整页重建**——
  // 上一版监听存储重建整个表单，输入框在重建过程中把文本写回存储
  // → 又触发广播 → 死循环重建，页面白屏卡死（连返回键都无响应）。
  late final TextEditingController _countCtl =
      TextEditingController(text: s.scanCount == 0 ? '' : '${s.scanCount}');
  late final TextEditingController _prefixCtl =
      TextEditingController(text: s.prefixFilter);
  late final TextEditingController _addPrefixCtl =
      TextEditingController(text: s.addPrefixText);
  late final TextEditingController _addSuffixCtl =
      TextEditingController(text: s.addSuffixText);
  late final TextEditingController _delFrontCtl = TextEditingController(
      text: s.deleteFrontCount > 0 ? '${s.deleteFrontCount}' : '');
  late final TextEditingController _delBackCtl =
      TextEditingController(text: s.deleteBackCount > 0 ? '${s.deleteBackCount}' : '');

  @override
  void initState() {
    super.initState();
    // 埋点：白屏排查用（日志窗口能看到走到哪一步）
    A4Log.stage('CFG 01 配置页 initState');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      A4Log.stage('CFG 03 配置页首帧已绘制');
    });
  }

  @override
  void dispose() {
    _countCtl.dispose();
    _prefixCtl.dispose();
    _addPrefixCtl.dispose();
    _addSuffixCtl.dispose();
    _delFrontCtl.dispose();
    _delBackCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    A4Log.stage('CFG 02 配置页 build');
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    Widget section(String title) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 4),
          child: Text(title,
              style: theme.textTheme.labelLarge?.copyWith(color: cs.primary)),
        );

    Widget row(String label, Widget control, {String? note}) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(label)),
                control,
              ],
            ),
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(note,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant)),
              ),
          ],
        );

    return Scaffold(
      appBar: AppBar(title: const Text('扫码配置')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('按系列自动记忆（${s.seriesId}），改动立即生效并保存',
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant)),

              section('扫描方式'),
              row(
                '自动扫描（连续扫描）',
                Switch(
                  value: s.autoScan,
                  onChanged: (v) => setState(() => s.autoScan = v),
                ),
                note: s.autoScan
                    ? '进入页面即持续识别，扫到一台后停 ${s.intervalMs} 毫秒继续下一台'
                    : '关闭后每按一次「扫一扫」主动识别一次',
              ),
              row(
                '连续扫描间隔',
                SizedBox(
                  width: 120,
                  child: DropdownButton<int>(
                    value: s.intervalMs,
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    items: const [300, 600, 1000, 1500, 2000]
                        .map((v) => DropdownMenuItem(
                              value: v,
                              child: Text('$v 毫秒'),
                            ))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => s.intervalMs = v);
                    },
                  ),
                ),
                note: '扫到一台后停多久再继续下一台（默认 600 毫秒）',
              ),

              section('数量与过滤'),
              row(
                '扫码个数',
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: _countCtl,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly
                    ],
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      hintText: '不限',
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    ),
                    onChanged: (v) =>
                        s.scanCount = int.tryParse(v.trim()) ?? 0,
                  ),
                ),
                note: '扫够个数后继续扫只震动提醒；留空 = 不限',
              ),
              row(
                '防止重复',
                Switch(
                  value: s.preventDuplicate,
                  onChanged: (v) => setState(() => s.preventDuplicate = v),
                ),
                note: '已扫过的码再出现只震动提醒，不重复加入',
              ),
              row(
                '过滤固定前缀才通过',
                SizedBox(
                  width: 140,
                  child: TextField(
                    controller: _prefixCtl,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      hintText: '不过滤',
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    ),
                    onChanged: (v) => s.prefixFilter = v,
                  ),
                ),
                note: '非空时：只接受以该前缀开头的码',
              ),

              section('码文本处理（默认全部不启用）'),
              row(
                '加前缀',
                _ToggleText(
                  enabled: s.addPrefixEnabled,
                  controller: _addPrefixCtl,
                  onEnabled: (v) => setState(() => s.addPrefixEnabled = v),
                  onText: (v) => s.addPrefixText = v,
                  hint: '拼在码前面',
                ),
              ),
              row(
                '加后缀',
                _ToggleText(
                  enabled: s.addSuffixEnabled,
                  controller: _addSuffixCtl,
                  onEnabled: (v) => setState(() => s.addSuffixEnabled = v),
                  onText: (v) => s.addSuffixText = v,
                  hint: '拼在码后面',
                ),
              ),
              row(
                '删除前面',
                _ToggleNum(
                  enabled: s.deleteFrontEnabled,
                  controller: _delFrontCtl,
                  onEnabled: (v) => setState(() => s.deleteFrontEnabled = v),
                  onCount: (v) => s.deleteFrontCount = v,
                  unit: '个字符',
                ),
              ),
              row(
                '删除后面',
                _ToggleNum(
                  enabled: s.deleteBackEnabled,
                  controller: _delBackCtl,
                  onEnabled: (v) => setState(() => s.deleteBackEnabled = v),
                  onCount: (v) => s.deleteBackCount = v,
                  unit: '个字符',
                ),
              ),
              if (l != null) ...[
                section('黑白名单（扫码时拦截）'),
                row(
                  '启用黑名单（名单内拦截）',
                  Switch(
                    value: l!.blacklistEnabled,
                    onChanged: (v) =>
                        setState(() => l!.setBlacklistEnabled(v)),
                  ),
                  note: '名单里的码扫进来会被拦下，不进扫码输入框',
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 6),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.block, size: 16),
                      label: Text('编辑黑名单（当前 ${l!.blacklistCount} 条）'),
                      onPressed: () async {
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => CodeListEditorPage(
                                kind: 'black', store: l!),
                          ),
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ),
                row(
                  '启用白名单（名单外拦截）',
                  Switch(
                    value: l!.whitelistEnabled,
                    onChanged: (v) =>
                        setState(() => l!.setWhitelistEnabled(v)),
                  ),
                  note: '只有名单里的码放行，其它一律拦下',
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 6),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.verified_user, size: 16),
                      label: Text('编辑白名单（当前 ${l!.whitelistCount} 条）'),
                      onPressed: () async {
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => CodeListEditorPage(
                                kind: 'white', store: l!),
                          ),
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ),
                Text('同一个码同时出现在两个名单时，以黑名单为准（拦截）。',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant)),
              ],

              const SizedBox(height: 8),
              Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('完成'),
                ),
              ),
            ],
          ),
        ),
    );
  }
}

/// 开关 + 文本框组合（加前缀 / 加后缀）。
class _ToggleText extends StatelessWidget {
  const _ToggleText({
    required this.enabled,
    required this.controller,
    required this.onEnabled,
    required this.onText,
    required this.hint,
  });

  final bool enabled;
  final TextEditingController controller;
  final ValueChanged<bool> onEnabled;
  final ValueChanged<String> onText;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Switch(value: enabled, onChanged: onEnabled),
        const SizedBox(width: 8),
        // 固定宽度：外层 Row 给非弹性子项的是「无界宽度」，
        // 这里再用 Expanded 会触发 RenderFlex 布局断言（白屏隐患）
        SizedBox(
          width: 130,
          child: TextField(
            controller: controller,
            enabled: enabled,
            decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(),
              hintText: hint,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            ),
            onChanged: onText,
          ),
        ),
      ],
    );
  }
}

/// 开关 + 数字框组合（删除前面 / 删除后面）。
class _ToggleNum extends StatelessWidget {
  const _ToggleNum({
    required this.enabled,
    required this.controller,
    required this.onEnabled,
    required this.onCount,
    required this.unit,
  });

  final bool enabled;
  final TextEditingController controller;
  final ValueChanged<bool> onEnabled;
  final ValueChanged<int> onCount;
  final String unit;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Switch(value: enabled, onChanged: onEnabled),
        const SizedBox(width: 8),
        Text('删除'),
        const SizedBox(width: 8),
        SizedBox(
          width: 64,
          child: TextField(
            controller: controller,
            enabled: enabled,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            ),
            onChanged: (v) => onCount(int.tryParse(v.trim()) ?? 0),
          ),
        ),
        const SizedBox(width: 6),
        Text(unit),
      ],
    );
  }
}

// -------------------- 黑白名单确认页 --------------------

/// 「确定」时若启用了黑 / 白名单：逐条标明哪些会被拦截，
/// 用户再点「确认推送」才把通过审核的码推回 ② 容器。
class ScanReviewPage extends StatelessWidget {
  const ScanReviewPage({super.key, required this.codes, required this.lists});

  final List<String> codes;
  final CodeListStore lists;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    // 逐条判定：黑名单优先（同码同时在两名单里 → 按黑名单拦截）
    final checks = <_ScanCheck>[];
    for (final c in codes) {
      final inBlack = lists.blacklistContains(c);
      final inWhite = lists.whitelistContains(c);
      if (lists.blacklistEnabled && inBlack) {
        final both = lists.whitelistEnabled && inWhite;
        checks.add(_ScanCheck(
          code: c,
          blocked: true,
          label: both ? '黑名单(优先)' : '黑名单',
          detail: both ? '同时也在白名单，按黑名单拦截' : '黑名单拦截',
        ));
      } else if (lists.whitelistEnabled && !inWhite) {
        checks.add(_ScanCheck(
          code: c,
          blocked: true,
          label: '不在白名单',
          detail: '白名单共 ${lists.whitelistCount} 条',
        ));
      } else if (lists.whitelistEnabled && inWhite) {
        checks.add(_ScanCheck(
          code: c,
          blocked: false,
          label: '白名单',
          detail: null,
        ));
      } else {
        checks.add(_ScanCheck(
          code: c,
          blocked: false,
          label: '通过',
          detail: null,
        ));
      }
    }
    final blocked = checks.where((e) => e.blocked).length;
    final passCount = codes.length - blocked;

    return Scaffold(
      appBar: AppBar(title: const Text('黑白名单确认')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _CountBadge(
                        label: '共 ${codes.length} 条',
                        color: cs.primaryContainer,
                        textColor: cs.onPrimaryContainer),
                    const SizedBox(width: 8),
                    _CountBadge(
                        label: '正常 $passCount 条',
                        color: Colors.green.withValues(alpha: 0.18),
                        textColor: Colors.green.shade800),
                    const SizedBox(width: 8),
                    _CountBadge(
                        label: '拦截 $blocked 条',
                        color: cs.errorContainer,
                        textColor: cs.error),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '被拦截的不会推送；同一个码同时出现在黑名单和白名单里时，'
                  '以黑名单为准（拦截）。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemExtent: 60,
              itemCount: checks.length,
              itemBuilder: (ctx, i) {
                final c = checks[i];
                return ListTile(
                  dense: true,
                  leading: Text(
                    '${i + 1}',
                    style: TextStyle(color: cs.outline),
                  ),
                  title: Text(
                    c.code,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 14,
                      letterSpacing: 1,
                    ),
                  ),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: c.blocked
                          ? cs.errorContainer
                          : Colors.green.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      c.label,
                      style: TextStyle(
                        fontSize: 12,
                        color: c.blocked ? cs.error : Colors.green.shade800,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  subtitle: c.detail == null
                      ? null
                      : Text(
                          c.detail!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: c.blocked ? cs.error : cs.onSurfaceVariant,
                          ),
                        ),
                );
              },
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            border: Border(top: BorderSide(color: cs.outlineVariant)),
          ),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(null),
                  child: const Text('返回继续扫'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  icon: const Icon(Icons.check, size: 20),
                  label: Text('确认推送（$passCount 台）'),
                  onPressed: passCount == 0
                      ? null
                      : () => Navigator.of(context).pop(
                            checks
                                .where((e) => !e.blocked)
                                .map((e) => e.code)
                                .toList(),
                          ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 单条码在黑白名单里的判定结果（确认页用）。
class _ScanCheck {
  const _ScanCheck({
    required this.code,
    required this.blocked,
    required this.label,
    this.detail,
  });

  final String code;
  final bool blocked;
  final String label;
  final String? detail;
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({
    required this.label,
    required this.color,
    required this.textColor,
  });

  final String label;
  final Color color;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
            fontSize: 12, fontWeight: FontWeight.w600, color: textColor),
      ),
    );
  }
}
