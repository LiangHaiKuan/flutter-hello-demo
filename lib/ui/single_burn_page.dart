import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ble/ble_link.dart';
import '../burn/burn_config.dart';
import '../burn/burn_history.dart';
import '../burn/burn_mode.dart';
import '../burn/burn_protocol.dart';
import '../burn/burn_session.dart';
import '../scan_input/scan_input.dart';
import '../series/series_profile.dart';
import 'burn_scan_page.dart';
import 'widgets/burn_widgets.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 四楼：单个号码烧录。
///
/// 连上就进这个页面，布局照旧 uni app 的录入页：
///   第 1 部分 输入框 + 右边相机（手动输入 / 扫码自动填）
///   第 2 部分 烧录按钮
///   第 3 部分 已成功烧录日志
///
/// 发的数据是自己拼的：`FF 55 AA 10 F4` + SN 的 ASCII。
/// 设备回成功 → 补发结束指令 → 断开 → 回搜索页继续下一台。
/// ═══════════════════════════════════════════════════════════════════
class SingleBurnPage extends StatefulWidget {
  const SingleBurnPage({
    super.key,
    required this.profile,
    required this.link,
    required this.deviceName,
  });

  final SeriesProfile profile;
  final BleLink link;
  final String deviceName;

  @override
  State<SingleBurnPage> createState() => _SingleBurnPageState();
}

class _SingleBurnPageState extends State<SingleBurnPage> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  final List<({String sn, String time})> _logs = [];
  bool _burning = false;

  BurnConfig get cfg => BurnConfig.instance;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onInputChanged);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onInputChanged);
    _ctrl.dispose();
    _focus.dispose();
    // 退出本页（不管怎么走的）都主动断开并释放通道
    widget.link.disconnect().catchError((_) {});
    widget.link.dispose();
    super.dispose();
  }

  void _onInputChanged() => setState(() {});

  String get _sn => _ctrl.text.trim();

  /// 实时预览要发出去的整包（现场核对用）。
  String get _previewHex {
    if (_sn.isEmpty) return '';
    return BurnProtocol.bytesToHex(
      BurnProtocol.buildSnPayload(cfg.headerHex, _sn),
    );
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _scanWithCamera() async {
    final codes = await ScanInput.open(context);
    if (!mounted || codes == null || codes.isEmpty) return;
    final first = codes.first.trim();
    if (first.isEmpty) return;
    _ctrl.text = first;
    _ctrl.selection = TextSelection.collapsed(offset: first.length);
    if (codes.length > 1) _toast('扫到 ${codes.length} 条，已填第一条');
  }

  Future<void> _burn() async {
    if (_burning) return;
    final sn = _sn;
    if (sn.isEmpty) {
      _toast('先输入或扫一个 SN');
      return;
    }
    if (!widget.link.isReady) {
      _toast('蓝牙已断开，请返回重新连接');
      return;
    }

    // 同一个 SN 烧过就提醒一次，避免现场重复写
    if (BurnHistory.instance.isCodeBurned(BurnMode.single, sn)) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('这个 SN 烧过了'),
          content: Text('$sn\n在「烧录数据」里有记录。确定再烧一遍？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('再烧一次'),
            ),
          ],
        ),
      );
      if (go != true) return;
    }

    setState(() => _burning = true);
    final payload = BurnProtocol.buildSnPayload(cfg.headerHex, sn);
    final outcome = await BurnSession(widget.link).burn(payload);
    if (!mounted) return;
    setState(() => _burning = false);

    if (outcome.isOk) {
      await BurnHistory.instance.markBurned(BurnMode.single, sn);
      if (!mounted) return;
      final time = BurnHistory.nowText();
      _logs.insert(0, (sn: sn, time: time));
      _ctrl.clear();
      _focus.requestFocus();

      final msg = 'SN $sn 已写入\n设备回包：${outcome.receivedHex}';
      final link = widget.link;
      await link.disconnect();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => BurnScanPage(
            profile: widget.profile,
            mode: BurnMode.single,
            successMessage: msg,
          ),
        ),
      );
      return;
    }

    await _showFailure(outcome);
  }

  Future<void> _showFailure(BurnOutcome outcome) async {
    if (!mounted) return;
    final body = StringBuffer();
    body.writeln('发送：${outcome.sentHex}');
    body.writeln('收到：${outcome.receivedHex.isEmpty ? '无' : outcome.receivedHex}');
    if (outcome.detail.isNotEmpty) {
      body.writeln();
      body.writeln(outcome.detail);
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(outcome.verdictLabel),
        content: SelectableText(body.toString()),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;

    return Scaffold(
      appBar: AppBar(
        title: const Text('单个号码烧录'),
        backgroundColor: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: cs.outlineVariant),
        ),
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: widget.link,
          builder: (context, _) => ListView(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
            children: [
              DeviceBar(
                deviceName: widget.deviceName,
                connected: widget.link.isReady,
              ),
              _buildInputCard(context, accent),
              _buildBurnCard(context, accent),
              _buildLogCard(context, accent),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInputCard(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final preview = _previewHex;

    return BurnCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BurnCardTitle(index: 1, title: '单个号码烧录', accent: accent),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 16),
                  inputFormatters: [
                    FilteringTextInputFormatter.deny(RegExp(r'\s')),
                  ],
                  decoration: InputDecoration(
                    hintText: '手动输入 SN，如 2603190102400001',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 14),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    suffixIcon: _sn.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () => _ctrl.clear(),
                          ),
                  ),
                  onSubmitted: (_) => _burn(),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 52,
                height: 48,
                child: FilledButton(
                  onPressed: _burning ? null : _scanWithCamera,
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    padding: EdgeInsets.zero,
                  ),
                  child: const Icon(Icons.photo_camera_outlined, size: 22),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '将要发送（${preview.length ~/ 2} 字节）',
                  style: theme.textTheme.labelSmall?.copyWith(color: cs.outline),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  preview.isEmpty
                      ? '固定头 ${BurnProtocol.prettyHex(cfg.headerHex)} + SN 的 ASCII'
                      : BurnProtocol.prettyHex(preview),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBurnCard(BuildContext context, Color accent) {
    return BurnCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BurnCardTitle(index: 2, title: '烧录', accent: accent),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: FilledButton.icon(
              onPressed: (_burning || _sn.isEmpty || !widget.link.isReady)
                  ? null
                  : _burn,
              icon: _burning
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.bolt, size: 20),
              label: Text(_burning ? '烧录中…（等设备回包）' : '点击烧录'),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                textStyle: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '成功后会补发结束指令 ${BurnProtocol.prettyHex(cfg.finishHex)} 并自动断开，'
            '回到搜索页连下一台。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.outline,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogCard(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return BurnCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BurnCardTitle(
            index: 3,
            title: '本次已成功烧录（${_logs.length}）',
            accent: accent,
          ),
          const SizedBox(height: 6),
          if (_logs.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text('暂无',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.outline)),
              ),
            )
          else
            for (final log in _logs.take(30))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Icon(Icons.check_circle,
                        size: 15, color: Colors.green.shade600),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        log.sn,
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 13),
                      ),
                    ),
                    Text(
                      log.time.substring(11),
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: cs.outline),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
