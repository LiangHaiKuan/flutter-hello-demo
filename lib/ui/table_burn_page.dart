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
import '../series/series_profile.dart';
import 'burn_scan_page.dart';
import 'widgets/burn_widgets.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 四楼：表格烧录（SN / HEX / 原版共用一套界面）。
///
/// 布局照旧 uni app 的表格页：
///   第 1 部分 定位（输入关键字 + 上一个/下一个）
///   第 2 部分 表格列表（一行一个码，点烧录 → 确认 → 发）
///
/// SN 模式：取 SM 码列，自己拼包（固定头 + ASCII）。
/// HEX 模式：取 HEX 列，表格里已经组装好，原样发。
/// 烧完自动跳到下一行（下次进来接着上次烧到的下一行）；
/// 成功即断开回搜索页，下一台重新连。
/// ═══════════════════════════════════════════════════════════════════
class TableBurnPage extends StatefulWidget {
  const TableBurnPage({
    super.key,
    required this.profile,
    required this.link,
    required this.mode,
    required this.deviceName,
  });

  final SeriesProfile profile;
  final BleLink link;
  final BurnMode mode;
  final String deviceName;

  @override
  State<TableBurnPage> createState() => _TableBurnPageState();
}

class _TableBurnPageState extends State<TableBurnPage> {
  static const double _rowHeight = 62;

  /// 锚点（待烧那行）上面留几行已烧的。
  ///
  /// 一屏 8 行，留 3 行在上头 → 已烧的看得到，待烧那行正好落在第 4 行，
  /// 现场一眼就知道「上一台烧的是哪条、这条接着烧」。
  static const int _rowsAbove = 3;

  final _keywordCtrl = TextEditingController();
  final _scroll = ScrollController();

  List<int> _matches = const <int>[];
  int _matchPos = 0;
  int _anchor = 0;
  bool _burning = false;
  bool _leaving = false;
  bool _canPop = false;

  BurnConfig get cfg => BurnConfig.instance;
  BurnTable get table => BurnTable.instance;

  @override
  void initState() {
    super.initState();
    // 接着上次烧到的地方往下：上次烧的那一行的下一行
    _anchor = _resumeRow();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToAnchor());
  }

  @override
  void dispose() {
    // 兜底：不管页面怎么走的，都断开并释放通道
    widget.link.disconnect().catchError((_) {});
    widget.link.dispose();
    _keywordCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 一进页面该定位到哪一行。
  ///
  /// 1) 有烧录记录 → 上次烧成功那一行的**下一行**（照旧 App 的续烧习惯）；
  /// 2) 没记录 → 第一条「能烧且没烧过」的行。
  ///
  /// 记录不分烧录方式（SN / HEX 共用进度）：SN 烧了第 10 行，
  /// 切到 HEX 进来一样落在第 11 行。
  int _resumeRow() {
    if (table.rowCount == 0) return 0;
    final last = BurnHistory.instance.lastBurnedCode();
    if (last != null) {
      final idx = table.indexOfCodeAny(last, widget.profile.spec.entries);
      if (idx >= 0) {
        final next = (idx + 1).clamp(0, table.rowCount - 1);
        // 换过表格 / 记录里那个码在表里出现多次时，idx+1 可能又落在「已烧」的行上
        // （以前就这样重复烧同一台，设备回的是已烧过的成功，现场看着像没反应）
        if (!_isBurnedRow(next)) return next;
        for (var i = next; i < table.rowCount; i++) {
          if (!_isBurnedRow(i)) return i;
        }
        return next;
      }
    }
    for (var i = 0; i < table.rowCount; i++) {
      final view = table.rowView(i, widget.mode);
      if (view == null || !view.valid) continue;
      if (!BurnHistory.instance.isCodeBurned(view.code)) return i;
    }
    return 0;
  }

  /// 这一行是不是已经烧过（空行不算已烧）。
  bool _isBurnedRow(int index) {
    final view = table.rowView(index, widget.mode);
    if (view == null || !view.valid) return false;
    return BurnHistory.instance.isCodeBurned(view.code);
  }

  void _scrollToAnchor() {
    if (!_scroll.hasClients) return;
    var from = _anchor - _rowsAbove;
    if (from < 0) from = 0;
    final target = (from * _rowHeight).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.jumpTo(target);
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
  ///
  /// `canPop` 先置 true 再 pop（PopScope 拦住的情况下，直接 pop 是无效的），
  /// 所以走一帧回调，等 PopScope 重建完再退。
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

  // ── 定位 ──────────────────────────────────────────────────────
  void _locate() {
    final found = table.findRows(_keywordCtrl.text, widget.mode);
    if (found.isEmpty) {
      _toast('表格里没找到「${_keywordCtrl.text.trim()}」');
      return;
    }
    setState(() {
      _matches = found;
      _matchPos = 0;
      _anchor = found.first;
    });
    _scrollToAnchor();
  }

  void _step(int dir) {
    if (_matches.isEmpty) {
      final next = (_anchor + dir).clamp(0, table.rowCount - 1);
      setState(() => _anchor = next);
      _scrollToAnchor();
      return;
    }
    setState(() {
      _matchPos = (_matchPos + dir + _matches.length) % _matches.length;
      _anchor = _matches[_matchPos];
    });
    _scrollToAnchor();
  }

  // ── 烧录 ──────────────────────────────────────────────────────
  /// 取字符串尾部 6 个十六进制字符（MAC 尾号）；不是纯 hex 就返回 null。
  static String? _hexTail(String raw) {
    final h = BurnProtocol.normalizeCode(raw);
    if (h.length < 6) return null;
    final tail = h.substring(h.length - 6);
    if (!RegExp(r'^[0-9A-F]{6}$').hasMatch(tail)) return null;
    return tail;
  }

  /// 这一行的码和当前连接的设备对不上？（只在「名称 = 前缀 + 尾号」的系列里查）
  ///
  /// T11 每行烧的整包末尾就是那台设备自己的 MAC，连错设备/导错表格时
  /// 设备不会认这包，现场看到的就是「发了没反应」。这里提前说一句。
  String? _deviceMismatch(String rowCode) {
    if (widget.profile.codeMode != SeriesCodeMode.namePrefixWithTail) {
      return null;
    }
    final rowTail = _hexTail(rowCode);
    final devTail = _hexTail(widget.deviceName);
    if (rowTail == null || devTail == null || rowTail == devTail) return null;
    return '这一行对应的是 …$rowTail，你现在连的是 …$devTail —— '
        '设备很可能不认这包（连错设备 / 导错表格）。';
  }

  Future<void> _askBurn(BurnRowView row) async {
    if (!row.valid) {
      _toast(row.reason.isEmpty ? '这一行不能烧' : row.reason);
      return;
    }
    if (!widget.link.isReady) {
      _toast('蓝牙已断开，请返回重新连接');
      return;
    }
    final preview = BurnProtocol.prettyHex(row.payloadHex);
    final bytes = preview.isEmpty ? 0 : preview.split(' ').length;
    final tooShort = bytes > 0 && bytes < 5;
    final mismatch = _deviceMismatch(row.code);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认烧录'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('第 ${row.index + 1} 行'),
            const SizedBox(height: 6),
            SelectableText(
              row.code,
              style: const TextStyle(
                  fontFamily: 'monospace', fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            Text('将发送（$bytes 字节）：',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: Theme.of(ctx).colorScheme.outline,
                    )),
            const SizedBox(height: 3),
            SelectableText(
              preview.length > 200 ? '${preview.substring(0, 200)}…' : preview,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
            if (mismatch != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: Theme.of(ctx).colorScheme.errorContainer.withValues(
                        alpha: 0.5,
                      ),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  mismatch,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.45,
                    color: Theme.of(ctx).colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ],
            if (tooShort) ...[
              const SizedBox(height: 10),
              Text(
                '这一行只有 $bytes 个字节，不像一包完整数据 ——\n'
                '大概率是「整包在第几列」配错了（现在取 ${cfg.hexColLetter} 列）。',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(ctx).colorScheme.error,
                  height: 1.45,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确定烧录'),
          ),
        ],
      ),
    );
    if (go != true) return;
    await _burn(row);
  }

  /// 每次烧录都记一笔流水（发了什么/收到什么/判定成什么），出问题能对账。
  Future<void> _logOutcome(String code, BurnOutcome outcome) {
    return BurnLog.add(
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
  }

  Future<void> _burn(BurnRowView row) async {
    setState(() => _burning = true);
    final List<int> payload;
    final BurnOutcome outcome;
    try {
      payload = widget.mode.sendsRawPayload
          ? BurnProtocol.buildRawPayload(row.payloadHex)
          : BurnProtocol.buildSnPayload(cfg.headerHex, row.code);
      outcome = await BurnSession(widget.link).burn(payload);
    } catch (e) {
      // 拼包/发送异常也不许把整页搞崩（以前这里会导致灰屏）
      if (!mounted) return;
      setState(() => _burning = false);
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('烧录出错'),
          content: SelectableText('$e\n\n第 ${row.index + 1} 行：${row.code}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
      return;
    }
    if (!mounted) return;
    setState(() => _burning = false);
    await _logOutcome(row.code, outcome);

    if (outcome.isOk) {
      await BurnHistory.instance.markBurned(widget.mode, row.code);
      if (!mounted) return;

      final msg = '第 ${row.index + 1} 行 ${row.code}\n'
          '发送：${_shortHex(outcome.sentHex)}\n'
          '设备回包：${outcome.receivedHex.isEmpty ? '无' : _shortHex(outcome.receivedHex)}';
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

    final body = StringBuffer();
    body.writeln('第 ${row.index + 1} 行：${row.code}');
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
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.mode.label),
              Text(
                _columnSummary(),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: _columnFillCount() == 0 ? cs.error : cs.outline,
                ),
              ),
            ],
          ),
          backgroundColor: cs.surface,
          surfaceTintColor: Colors.transparent,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(height: 1, color: cs.outlineVariant),
          ),
        ),
        body: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([widget.link, BurnHistory.instance]),
            builder: (context, _) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                  child: Column(
                    children: [
                      DeviceBar(
                        deviceName: widget.deviceName,
                        connected: widget.link.isReady,
                      ),
                      _buildLocateCard(context, accent),
                    ],
                  ),
                ),
                Expanded(child: _buildTable(context, accent)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 本次取哪一列（0 基）。
  int get _activeCol =>
      widget.mode.sendsRawPayload || widget.mode == BurnMode.lookup
          ? cfg.hexCol
          : cfg.snCol;

  String get _activeColLetter => BurnConfig.indexToLetter(_activeCol);

  int _columnFillCount() => table.fillCountOf(_activeCol);

  String _columnSummary() =>
      '取 $_activeColLetter 列 · 共 ${table.rowCount} 行 · 该列有 $_columnFillCount() 行数据';

  Widget _buildLocateCard(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return BurnCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BurnCardTitle(index: 1, title: '定位', accent: accent),
          if (cfg.tablePath.isEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cs.errorContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                '现在用的是内置示例表格（那 6 行是假的）—— 回上一页「导入表格」再烧',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: cs.onErrorContainer, height: 1.4),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _keywordCtrl,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
                  decoration: InputDecoration(
                    hintText: '输入码里的片段，如 260319',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onSubmitted: (_) => _locate(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _locate,
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  minimumSize: const Size(64, 44),
                ),
                child: const Text('定位'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton(
                onPressed: table.rowCount == 0 ? null : () => _step(-1),
                child: const Text('上一个'),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _matches.isEmpty
                      ? '共 ${table.rowCount} 行 · 当前第 ${_anchor + 1} 行'
                      : '匹配 ${_matches.length} 条 · ${_matchPos + 1}/${_matches.length}'
                          ' · 第 ${_anchor + 1} 行',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: table.rowCount == 0 ? null : () => _step(1),
                child: const Text('下一个'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 列诊断：只列「哪几列有数据」，一句话说完（现场改列号时够用）。
  String _columnDigest() {
    final fills = table.columnFillCount();
    final parts = <String>[];
    for (var i = 0; i < fills.length; i++) {
      if (fills[i] == 0) continue;
      parts.add(BurnConfig.indexToLetter(i));
    }
    if (parts.isEmpty) return '整张表都没有数据，回上一页重新导入';
    return '有数据的列：${parts.join('、')}';
  }

  Widget _buildTable(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (table.rowCount == 0) {
      return _EmptyHint(
        title: '表格是空的',
        body: '现在用的是：${table.name}\n回上一页点「导入表格」，支持 .xlsx / .csv',
      );
    }

    if (_columnFillCount() == 0) {
      return _EmptyHint(
        title: '$_activeColLetter 列没有数据',
        body: '表格共 ${table.rowCount} 行，但 $_activeColLetter 列全是空的。\n\n'
            '${_columnDigest()}\n\n'
            '回上一页把「${widget.mode.sendsRawPayload ? cfg.spec.hexColLabel : cfg.spec.snColLabel}」'
            '改成上面有数据的那一列。',
        onBack: _leave,
      );
    }

    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 20),
      itemCount: table.rowCount,
      itemExtent: _rowHeight,
      itemBuilder: (context, index) {
        final row = table.rowView(index, widget.mode);
        if (row == null) return const SizedBox.shrink();
        final burned = BurnHistory.instance.isCodeBurned(row.code);
        return _TableRow(
          row: row,
          burned: burned,
          focused: index == _anchor,
          accent: accent,
          busy: _burning,
          onBurn: () => _askBurn(row),
        );
      },
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({
    required this.title,
    required this.body,
    this.onBack,
  });

  final String title;
  final String body;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Icon(Icons.table_chart_outlined, size: 44, color: cs.outline),
          const SizedBox(height: 12),
          Text(
            title,
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700, color: cs.error),
          ),
          const SizedBox(height: 10),
          Text(
            body,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
          ),
          if (onBack != null) ...[
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onBack,
              child: const Text('返回上一页改列号'),
            ),
          ],
        ],
      ),
    );
  }
}

class _TableRow extends StatelessWidget {
  const _TableRow({
    required this.row,
    required this.burned,
    required this.focused,
    required this.accent,
    required this.busy,
    required this.onBurn,
  });

  final BurnRowView row;
  final bool burned;
  final bool focused;
  final Color accent;
  final bool busy;
  final VoidCallback onBurn;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: focused
            ? accent.withValues(alpha: 0.07)
            : (burned
                ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                : null),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: focused ? accent.withValues(alpha: 0.5) : cs.outlineVariant,
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(
              '${row.index + 1}',
              style: theme.textTheme.labelSmall?.copyWith(color: cs.outline),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.valid
                      ? row.code
                      : (row.reason.isEmpty ? '（空）' : row.reason),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    color: row.valid ? null : cs.error,
                    decoration: burned ? TextDecoration.lineThrough : null,
                  ),
                ),
                if (row.valid)
                  Text(
                    '${row.payloadHex.length ~/ 2} 字节',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: cs.outline, fontSize: 10),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          if (burned)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.green.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '已烧录',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: Colors.green.shade700),
              ),
            )
          else
            FilledButton(
              onPressed: (busy || !row.valid) ? null : onBurn,
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                minimumSize: const Size(60, 32),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                textStyle: const TextStyle(fontSize: 12),
              ),
              child: const Text('烧录'),
            ),
        ],
      ),
    );
  }
}
