import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../data/send_record.dart';
import '../data/send_record_store.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 数据记录容器（工作页第 2 个卡片）
///
/// - 无记录时**整体隐藏**（首次使用不占屏幕）；
/// - 固定高度，表格可左右（列多）/ 上下（行多）滚动；
/// - 左右箭头切换不同轮次的表（一轮 = 点一次「开始批量下发」= 一张表）；
/// - 支持：导出此表 CSV / 导出全部 CSV / 删除此表 / 删除全部；
/// - 导出后走系统分享面板，可保存到任意目录 / 发微信 / 传电脑。
/// ═══════════════════════════════════════════════════════════════════
class RecordTableCard extends StatefulWidget {
  const RecordTableCard({
    super.key,
    required this.store,
    this.indexLabel = '③',
  });

  final SendRecordStore store;

  /// 容器序号标签（各系列容器顺序一致，默认「③」）。
  final String indexLabel;

  @override
  State<RecordTableCard> createState() => _RecordTableCardState();
}

class _RecordTableCardState extends State<RecordTableCard> {
  /// 固定容器高度（表格可视区）。
  static const double _tableHeight = 232;

  final ScrollController _hCtrl = ScrollController();
  final ScrollController _vCtrl = ScrollController();

  SendRecordSchema get _schema => widget.store.schema;

  @override
  void dispose() {
    _hCtrl.dispose();
    _vCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final store = widget.store;
        if (store.isEmpty) return const SizedBox.shrink();

        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final round = store.currentRound;
        if (round == null) return const SizedBox.shrink();

        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _titleRow(context, store, round, cs, theme),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    height: _tableHeight,
                    decoration: BoxDecoration(
                      border: Border.all(color: cs.outlineVariant),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: _table(context, round, cs, theme),
                  ),
                ),
                const SizedBox(height: 8),
                _buttonRow(context, store, cs),
              ],
            ),
          ),
        );
      },
    );
  }

  // -------------------- 标题 + 翻页 --------------------

  Widget _titleRow(
    BuildContext context,
    SendRecordStore store,
    SendRound round,
    ColorScheme cs,
    ThemeData theme,
  ) {
    final total = store.rounds.length;
    final idx = store.currentIndex;
    final okCount = round.records.where((r) => r.success).length;
    final failCount = round.records.length - okCount;

    return Row(
      children: [
        Icon(Icons.table_chart_outlined, size: 18, color: cs.primary),
        const SizedBox(width: 6),
        Text('${widget.indexLabel} 数据记录',
            style: theme.textTheme.labelLarge
                ?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '第 ${idx + 1}/$total 轮 · ${round.createdAt} · '
            '${round.records.length} 台（成功 $okCount / 失败 $failCount）'
            '${round.title.isEmpty ? '' : ' · ${round.title}'}',
            style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '上一轮',
          icon: const Icon(Icons.chevron_left),
          onPressed: idx > 0 ? store.prevRound : null,
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '下一轮',
          icon: const Icon(Icons.chevron_right),
          onPressed: idx < total - 1 ? store.nextRound : null,
        ),
      ],
    );
  }

  // -------------------- 表格 --------------------

  Widget _table(
    BuildContext context,
    SendRound round,
    ColorScheme cs,
    ThemeData theme,
  ) {
    final cols = _schema.columns;
    final totalWidth = cols.fold<double>(0, (s, c) => s + c.width);
    final rows = round.records;

    return Scrollbar(
      controller: _hCtrl,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _hCtrl,
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: totalWidth,
          child: Column(
            children: [
              // 表头（CSV 第 2 行的列标题）
              Container(
                height: 34,
                color: cs.surfaceContainerHighest,
                child: Row(
                  children: cols
                      .map((c) => _cell(c.label,
                          c.width, theme, bold: true, color: cs.onSurface))
                      .toList(),
                ),
              ),
              Expanded(
                child: Scrollbar(
                  controller: _vCtrl,
                  thumbVisibility: true,
                  child: ListView.builder(
                    controller: _vCtrl,
                    itemCount: rows.length,
                    itemExtent: 34,
                    itemBuilder: (context, i) {
                      final r = rows[i];
                      return Container(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                                color: cs.outlineVariant.withValues(alpha: 0.5),
                                width: 0.5),
                          ),
                        ),
                        child: Row(
                          children: cols.map((c) {
                            final isResult = c.key == 'result';
                            final value = c.value(r);
                            return _cell(
                              value,
                              c.width,
                              theme,
                              color: isResult
                                  ? (r.success
                                      ? Colors.green.shade700
                                      : Colors.red.shade700)
                                  : null,
                              bold: isResult,
                              tooltip: value.isEmpty ? null : value,
                            );
                          }).toList(),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cell(
    String text,
    double width,
    ThemeData theme, {
    bool bold = false,
    Color? color,
    String? tooltip,
  }) {
    Widget child = Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          fontSize: 11.5,
          color: color,
          fontWeight: bold ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
    );
    if (tooltip != null) {
      child = Tooltip(message: tooltip, child: child);
    }
    return child;
  }

  // -------------------- 操作按钮 --------------------

  Widget _buttonRow(
    BuildContext context,
    SendRecordStore store,
    ColorScheme cs,
  ) {
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        _actionButton(
          icon: Icons.ios_share,
          label: '导出此表',
          onPressed: () => _exportRound(context, store, store.currentIndex),
        ),
        _actionButton(
          icon: Icons.download_for_offline_outlined,
          label: '导出全部',
          onPressed: () => _exportAll(context, store),
        ),
        _actionButton(
          icon: Icons.delete_outline,
          label: '删除此表',
          danger: true,
          onPressed: () => _deleteCurrent(context, store),
        ),
        _actionButton(
          icon: Icons.delete_forever,
          label: '删除全部',
          danger: true,
          onPressed: () => _deleteAll(context, store),
        ),
      ],
    );
  }

  Widget _actionButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool danger = false,
  }) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: danger ? Colors.red.shade700 : null,
        side: BorderSide(
            color: danger
                ? Colors.red.withValues(alpha: 0.4)
                : Theme.of(context).colorScheme.outlineVariant),
      ),
    );
  }

  // -------------------- 导出 / 删除 --------------------

  Future<void> _exportRound(
      BuildContext context, SendRecordStore store, int index) async {
    final path = await store.exportRound(index);
    if (!mounted) return;
    if (path == null) {
      _toast(context, '导出失败，请重试');
      return;
    }
    await _shareFile(path);
  }

  Future<void> _exportAll(BuildContext context, SendRecordStore store) async {
    final paths = await store.exportAll();
    if (!mounted) return;
    if (paths.isEmpty) {
      _toast(context, '导出失败，请重试');
      return;
    }
    if (paths.length == 1) {
      await _shareFile(paths.first);
      return;
    }
    // 多文件：一次性分享全部，系统面板里可保存到目录
    await Share.shareXFiles(
      paths.map((p) => XFile(p)).toList(),
      text: '${store.seriesId} 产线数据记录（共 ${paths.length} 张表）',
    );
  }

  Future<void> _shareFile(String path) async {
    await Share.shareXFiles([XFile(path)], text: '${widget.store.seriesId} 产线数据记录');
  }

  Future<void> _deleteCurrent(
      BuildContext context, SendRecordStore store) async {
    final ok = await _confirm(context, '删除此表', '确定删除当前这张数据表吗？删除后不可恢复。');
    if (ok != true) return;
    await store.deleteCurrentRound();
    if (mounted) _toast(context, '已删除当前表');
  }

  Future<void> _deleteAll(BuildContext context, SendRecordStore store) async {
    final ok = await _confirm(
        context, '删除全部', '确定删除全部 ${store.rounds.length} 张数据表吗？删除后不可恢复。');
    if (ok != true) return;
    await store.deleteAll();
    if (mounted) _toast(context, '已删除全部数据表');
  }

  Future<bool?> _confirm(
      BuildContext context, String title, String content) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  void _toast(BuildContext context, String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 2),
      ));
  }
}
