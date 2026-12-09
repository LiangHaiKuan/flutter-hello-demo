import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ble/ble_link.dart';
import '../burn/burn_config.dart';
import '../burn/burn_history.dart';
import '../burn/burn_log.dart';
import '../burn/burn_mode.dart';
import '../burn/burn_protocol.dart';
import '../burn/burn_session.dart';
import '../burn/burn_table.dart';
import '../scan_input/scan_input.dart';
import '../series/series_profile.dart';
import 'burn_scan_page.dart';
import 'widgets/burn_widgets.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 四楼：输入型烧录页（两种模式共用一套界面）。
///
///   [BurnMode.single]（自营）：
///     输入/扫码一个 SN → 自己拼包（固定头 + ASCII）→ 发 → 成功后断开回搜索页。
///
///   [BurnMode.lookup]（T11，照旧 App 的"扫码输入"）：
///     输入码片段 → 在表格「码列」里查唯一一行 → 发那一行现成的整包；
///     成功后**不断开**，清空输入框接着烧下一台。
/// ═══════════════════════════════════════════════════════════════════
class SingleBurnPage extends StatefulWidget {
  const SingleBurnPage({
    super.key,
    required this.profile,
    required this.link,
    required this.deviceName,
    required this.mode,
  });

  final SeriesProfile profile;
  final BleLink link;
  final String deviceName;
  final BurnMode mode;

  @override
  State<SingleBurnPage> createState() => _SingleBurnPageState();
}

class _SingleBurnPageState extends State<SingleBurnPage> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  final List<({String code, String time})> _logs = [];
  bool _burning = false;
  bool _leaving = false;
  bool _canPop = false;

  BurnConfig get cfg => BurnConfig.instance;
  BurnTable get table => BurnTable.instance;

  /// 是否是「查表」模式（T11 扫码输入）。
  bool get _isLookup => widget.mode == BurnMode.lookup;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onInputChanged);
    if (_isLookup) table.loadIfNeeded(widget.profile.id, widget.profile.spec);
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

  String get _input => _ctrl.text.trim();

  /// 查表模式下的匹配行号（0/多 都算没定位到唯一一台）。
  List<int> get _matches =>
      _isLookup ? table.findRows(_input, BurnMode.lookup) : const <int>[];

  /// 查表模式：唯一匹配的那一行（其余情况 null）。
  BurnRowView? get _matchedRow {
    final m = _matches;
    if (m.length != 1) return null;
    return table.rowView(m.first, BurnMode.lookup);
  }

  /// 实时预览要发出去的整包（现场核对用）。
  String get _previewHex {
    if (_input.isEmpty) return '';
    if (_isLookup) return _matchedRow?.payloadHex ?? '';
    return BurnProtocol.bytesToHex(
      BurnProtocol.buildSnPayload(cfg.headerHex, _input),
    );
  }

  /// 输入框下的辅助提示。
  String? get _hint {
    if (!_isLookup || _input.isEmpty) return null;
    final m = _matches;
    if (m.isEmpty) return '表格里没有匹配的码';
    if (m.length > 1) return '匹配到 ${m.length} 行，请再多输几位';
    return '补全为：${table.rowView(m.first, BurnMode.lookup)?.code ?? ''}';
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// 长 hex 只显示头尾，弹窗里不至于刷满屏。
  static String _shortHex(String hex) {
    if (hex.length <= 60) return hex;
    return '${hex.substring(0, 40)}…${hex.substring(hex.length - 12)}';
  }

  /// 离开本页：先断蓝牙，再返回（现场要求「返回就得断开」）。
  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    try {
      await widget.link.disconnect().timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (!mounted) return;
    setState(() => _canPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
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
    final input = _input;
    if (input.isEmpty) {
      _toast(_isLookup ? '先输入或扫一个号码' : '先输入或扫一个 SN');
      return;
    }
    if (!widget.link.isReady) {
      _toast('蓝牙已断开，请返回重新连接');
      return;
    }

    // 要发的整包 + 这一笔记录的码
    final List<int> payload;
    final String code;
    if (_isLookup) {
      final m = _matches;
      if (m.isEmpty) {
        _toast('表格里没查到「$input」，检查号码或表格');
        return;
      }
      if (m.length > 1) {
        _toast('匹配到 ${m.length} 行，请输入更完整的号码');
        return;
      }
      final row = table.rowView(m.first, BurnMode.lookup);
      if (row == null || !row.valid) {
        _toast(row?.reason.isNotEmpty == true ? row!.reason : '这一行不能烧');
        return;
      }
      payload = BurnProtocol.buildRawPayload(row.payloadHex);
      code = row.code;
    } else {
      payload = BurnProtocol.buildSnPayload(cfg.headerHex, input);
      code = input;
    }

    // 同一个码烧过就提醒一次，避免现场重复写
    if (BurnHistory.instance.isCodeBurned(code)) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('这个号码烧过了'),
          content: Text('$code\n在「烧录数据」里有记录。确定再烧一遍？'),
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
    final outcome = await BurnSession(widget.link).burn(payload);
    if (!mounted) return;
    setState(() => _burning = false);
    // 每次烧录都留一条流水，出问题能对账
    await BurnLog.add(
      seriesId: widget.profile.id,
      mode: widget.mode.label,
      device: widget.deviceName,
      code: code,
      sentHex: outcome.sentHex,
      receivedHex: outcome.receivedHex,
      verdict: outcome.verdictLabel,
      echoDropped: outcome.echoDropped,
      elapsedMs: outcome.elapsedMs,
      note: outcome.detail,
    );

    if (outcome.isOk) {
      await BurnHistory.instance.markBurned(widget.mode, code);
      if (!mounted) return;
      _logs.insert(0, (code: code, time: BurnHistory.nowText()));

      final msg = '号码 $code\n'
          '发送：${_shortHex(outcome.sentHex)}\n'
          '设备回包：${outcome.receivedHex.isEmpty ? '无' : _shortHex(outcome.receivedHex)}';

      // 查表模式：保持连接，留在原页接着烧
      if (cfg.spec.keepConnected) {
        _ctrl.clear();
        _focus.requestFocus();
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: Icon(Icons.check_circle,
                color: Colors.green.shade600, size: 40),
            title: const Text('烧录成功'),
            content: Text(msg),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('继续烧下一台'),
              ),
            ],
          ),
        );
        return;
      }

      _ctrl.clear();
      final link = widget.link;
      await link.disconnect();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => BurnScanPage(
            profile: widget.profile,
            mode: widget.mode,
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
    body.writeln('发送：${_shortHex(outcome.sentHex)}');
    body.writeln('收到：${outcome.receivedHex.isEmpty ? '无' : _shortHex(outcome.receivedHex)}');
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
            onPressed: () {
              Clipboard.setData(ClipboardData(text: body.toString()));
              Navigator.of(ctx).pop();
            },
            child: const Text('复制后关闭'),
          ),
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

    return PopScope(
      canPop: _canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.mode.label),
          backgroundColor: cs.surface,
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
      ),
    );
  }

  Widget _buildInputCard(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final preview = _previewHex;
    final hint = _hint;

    return BurnCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BurnCardTitle(index: 1, title: widget.mode.label, accent: accent),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  style:
                      const TextStyle(fontFamily: 'monospace', fontSize: 16),
                  inputFormatters: [
                    FilteringTextInputFormatter.deny(RegExp(r'\s')),
                  ],
                  decoration: InputDecoration(
                    hintText: _isLookup
                        ? '输入号码片段，如 35E545 / 260319'
                        : '手动输入 SN，如 2603190102400001',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 14),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    suffixIcon: _input.isEmpty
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
          if (hint != null) ...[
            const SizedBox(height: 6),
            Text(
              hint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: hint.startsWith('补全为') ? accent : cs.error,
              ),
            ),
          ],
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
                  preview.isEmpty
                      ? '将要发送'
                      : '将要发送（${preview.length ~/ 2} 字节）',
                  style: theme.textTheme.labelSmall?.copyWith(color: cs.outline),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  preview.isEmpty
                      ? (_isLookup
                          ? '从表格里查到这个号码对应的整包'
                          : '固定头 ${BurnProtocol.prettyHex(cfg.headerHex)} + SN 的 ASCII')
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
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final finish = BurnProtocol.prettyHex(cfg.finishHex);
    final note = cfg.spec.keepConnected
        ? '成功后留在本页、保持连接，清空输入框直接烧下一台。'
        : (finish.isEmpty
            ? '成功后自动断开，回到搜索页连下一台。'
            : '成功后会补发结束指令 $finish 并自动断开，回到搜索页连下一台。');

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
              onPressed: (_burning || _input.isEmpty || !widget.link.isReady)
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
          Text(note, style: theme.textTheme.bodySmall?.copyWith(color: cs.outline)),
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
                    style: theme.textTheme.bodySmall?.copyWith(color: cs.outline)),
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
                        log.code,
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
