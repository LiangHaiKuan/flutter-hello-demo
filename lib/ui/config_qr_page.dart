import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/bt_param_store.dart';
import '../util/a4_log.dart';
import '../util/scan_feedback.dart';

/// 二维码页的两个页签。
enum ConfigQrTab { show, scan }

/// ═══════════════════════════════════════════════════════════════════
/// 配置二维码（蓝牙参数的第 6 行）
///
/// - 「生成」：把当前系列的整套参数编码成纯文本二维码，另一台手机扫一下
///   就能拿到一模一样的服务/特征 UUID 和指令列表，不用重复手填；
/// - 「导入」：扫别人的配置二维码，解析后覆盖当前系列参数。
///
/// 文本格式见 `bt_param_store.dart` 顶部注释（首行 `BLCFG<版本号>`）。
/// 版本号对不上时：只按能识别的字段导入，不会牛头不对马嘴。
/// ═══════════════════════════════════════════════════════════════════
class ConfigQrPage extends StatefulWidget {
  const ConfigQrPage({
    super.key,
    required this.store,
    required this.seriesName,
    this.initialTab = ConfigQrTab.show,
  });

  final BtParamStore store;
  final String seriesName;
  final ConfigQrTab initialTab;

  @override
  State<ConfigQrPage> createState() => _ConfigQrPageState();
}

class _ConfigQrPageState extends State<ConfigQrPage> {
  late ConfigQrTab _tab = widget.initialTab;
  late String _qrText = widget.store.toQrText();

  MobileScannerController? _ctl;
  bool _cameraReady = false;
  String? _cameraError;
  bool _handled = false;

  @override
  void initState() {
    super.initState();
    if (_tab == ConfigQrTab.scan) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openCamera());
    }
  }

  @override
  void dispose() {
    _ctl?.dispose();
    super.dispose();
  }

  void _switchTab(ConfigQrTab tab) {
    if (tab == _tab) return;
    setState(() {
      _tab = tab;
      _handled = false;
    });
    if (tab == ConfigQrTab.scan) {
      _openCamera();
    } else {
      final ctl = _ctl;
      _ctl = null;
      _cameraReady = false;
      ctl?.dispose();
      setState(() => _qrText = widget.store.toQrText());
    }
  }

  Future<void> _openCamera() async {
    if (_cameraReady) return;
    final status = await Permission.camera.request();
    if (!mounted) return;
    if (!status.isGranted) {
      setState(() => _cameraError = '需要相机权限才能扫码，请在系统设置里授予');
      return;
    }
    final ctl = MobileScannerController(
      autoStart: true,
      torchEnabled: false,
      detectionSpeed: DetectionSpeed.normal,
      facing: CameraFacing.back,
    );
    if (!mounted) {
      await ctl.dispose();
      return;
    }
    setState(() {
      _ctl = ctl;
      _cameraReady = true;
      _cameraError = null;
    });
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    String? text;
    for (final b in capture.barcodes) {
      final v = b.rawValue;
      if (v != null && v.trim().isNotEmpty) {
        text = v;
        break;
      }
    }
    if (text == null) return;

    // 只认本工具的配置二维码，别的码直接忽略（不打断扫码）
    if (!text.toUpperCase().startsWith(kQrMagic)) {
      final preview = text.length > 20 ? text.substring(0, 20) : text;
      A4Log.detail('扫到非配置二维码，已忽略: $preview');
      return;
    }
    _handled = true;
    ScanFeedback.success();
    _confirmImport(text);
  }

  Future<void> _confirmImport(String text) async {
    final parsed = BtParamStore.parseQrText(text);
    if (!parsed.ok) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('无法导入'),
          content: Text(parsed.message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('重新扫'),
            ),
          ],
        ),
      );
      _handled = false;
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入这份配置？'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('格式版本：v${parsed.version}'
                  '${parsed.namedCount > 0 ? '（${parsed.namedCount} 条带名称）' : ''}'),
              const SizedBox(height: 6),
              Text('服务 UUID：${parsed.serviceUuid.isEmpty ? '（不变）' : parsed.serviceUuid}'),
              Text('发送特征：${parsed.writeUuid.isEmpty ? '（不变）' : parsed.writeUuid}'),
              Text('通知特征：${parsed.notifyUuid.isEmpty ? '（不变）' : parsed.notifyUuid}'),
              const SizedBox(height: 6),
              Text('指令 ${parsed.commands.length} 条'),
              for (var i = 0; i < parsed.commands.length; i++)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${i + 1}. '
                    '${parsed.commands[i].name.trim().isEmpty ? '' : '【${parsed.commands[i].name.trim()}】'}'
                    '[${parsed.commands[i].format.label}] '
                    '${parsed.commands[i].text}'
                    '${parsed.commands[i].checkSuccess ? ' · 校验成功' : ''}'
                    '${parsed.commands[i].checkFail ? ' · 校验失败' : ''}',
                    style: const TextStyle(
                        fontFamily: 'monospace', fontSize: 12.5),
                  ),
                ),
              if (!parsed.hasNameField) ...[
                const SizedBox(height: 8),
                Text(
                  '这份二维码没带指令名称（只有 8 段的老写法），'
                  '导入后名称留空，手动补几个字就行',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(ctx).colorScheme.outline),
                ),
              ],
              if (parsed.unknownLines > 0) ...[
                const SizedBox(height: 8),
                Text(
                  '有 ${parsed.unknownLines} 项本版本不认识，已跳过'
                  '（二维码可能来自更新的 App）',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(ctx).colorScheme.outline),
                ),
              ],
              const SizedBox(height: 10),
              const Text('导入后会覆盖当前系列的服务/特征 UUID 与指令列表。',
                  style: TextStyle(fontSize: 12)),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('覆盖导入'),
          ),
        ],
      ),
    );

    if (ok != true) {
      _handled = false;
      return;
    }
    widget.store.applyQr(parsed);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_tab == ConfigQrTab.show ? '配置二维码' : '扫码导入配置'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: SegmentedButton<ConfigQrTab>(
                    segments: const [
                      ButtonSegment(
                        value: ConfigQrTab.show,
                        icon: Icon(Icons.qr_code_2, size: 18),
                        label: Text('生成'),
                      ),
                      ButtonSegment(
                        value: ConfigQrTab.scan,
                        icon: Icon(Icons.qr_code_scanner, size: 18),
                        label: Text('扫码导入'),
                      ),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (s) => _switchTab(s.first),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      body: _tab == ConfigQrTab.show ? _buildShow() : _buildScan(),
    );
  }

  // -------------------- 生成页 --------------------

  Widget _buildShow() {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: cs.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text('${widget.seriesName} · 蓝牙参数',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text('用另一台手机在本页「扫码导入」，即可复用同一套参数',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.outline)),
                const SizedBox(height: 14),
                Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(12),
                  child: _buildQr(),
                ),
                const SizedBox(height: 12),
                Text('格式版本 v$kQrFormatVersion（指令名称一起编码）',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.outline)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.copy_all, size: 18),
                label: const Text('复制配置文本'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: _qrText));
                  if (!mounted) return;
                  _toast('配置文本已复制，可发微信传给另一台手机');
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('刷新'),
                onPressed: () => setState(() {
                  _qrText = widget.store.toQrText();
                }),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text('二维码里的内容（纯文本，可读可核对）',
            style: theme.textTheme.labelLarge),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: SelectableText(
            _qrText,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQr() {
    var size = MediaQuery.of(context).size.width - 100;
    if (size < 180) size = 180;
    if (size > 320) size = 320;
    try {
      return QrImageView(
        data: _qrText,
        version: QrVersions.auto,
        size: size,
        backgroundColor: Colors.white,
        eyeStyle: const QrEyeStyle(
          eyeShape: QrEyeShape.square,
          color: Colors.black,
        ),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Colors.black,
        ),
        errorStateBuilder: (ctx, err) => Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            '内容太长，二维码装不下（${err.toString()}）。\n'
            '可以减少指令条数，或改用「复制配置文本」传过去。',
            style: const TextStyle(fontSize: 12, color: Colors.red),
          ),
        ),
      );
    } catch (e) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text('生成二维码失败：$e',
            style: const TextStyle(fontSize: 12, color: Colors.red)),
      );
    }
  }

  // -------------------- 扫码页 --------------------

  Widget _buildScan() {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final err = _cameraError;
    if (err != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.no_photography_outlined, size: 40, color: cs.outline),
              const SizedBox(height: 12),
              Text(err, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () {
                  setState(() => _cameraError = null);
                  _openCamera();
                },
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    final ctl = _ctl;
    return Stack(
      children: [
        if (ctl != null)
          MobileScanner(
            controller: ctl,
            onDetect: _onDetect,
            errorBuilder: (ctx, e) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('相机启动失败：${e.errorCode}',
                    textAlign: TextAlign.center),
              ),
            ),
          )
        else
          const Center(child: CircularProgressIndicator()),
        // 取景框
        Center(
          child: Container(
            width: 240,
            height: 240,
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white, width: 2),
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 32,
          child: Column(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '对准配置二维码（$kQrMagic 开头）',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '扫到别的内容会自动忽略，不会误导入',
                style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }
}
