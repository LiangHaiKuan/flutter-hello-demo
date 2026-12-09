import 'package:flutter/material.dart';

import '../burn/burn_config.dart';
import '../burn/burn_history.dart';
import '../burn/burn_mode.dart';
import '../burn/burn_table.dart';
import '../config/app_meta.dart';
import '../series/series_profile.dart';
import 'burn_history_page.dart';
import 'burn_scan_page.dart';
import 'widgets/section_card.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 二楼：自营系列（T11 同款）的烧录首页。
///
/// 布局照旧 uni app 的配置页：
///   ① 三个烧录入口（单个号码 / 表格 SN / 表格 HEX）
///   ② 列配置（SM 码第几列 · HEX 第几列）
///   ③ 表格（表格名 + 行数 + 路径 + 更改表格）
///   ④ 烧录数据（历史记录）
///   ⑤ 服务和特征（服务 / RX / TX）
///   ⑥ 高级（指令头 / 结束指令 / 成功失败回包 / 收发参数）
///
/// 点任何一个入口 → 蓝牙搜索页 → 连上 → 对应的烧录界面。
/// ═══════════════════════════════════════════════════════════════════
class BurnMethodPage extends StatefulWidget {
  const BurnMethodPage({super.key, required this.profile});

  final SeriesProfile profile;

  @override
  State<BurnMethodPage> createState() => _BurnMethodPageState();
}

class _BurnMethodPageState extends State<BurnMethodPage> {
  final _snColCtrl = TextEditingController();
  final _hexColCtrl = TextEditingController();
  bool _loading = true;

  BurnConfig get cfg => BurnConfig.instance;
  BurnTable get table => BurnTable.instance;

  @override
  void initState() {
    super.initState();
    _snColCtrl.text = cfg.snColLetter;
    _hexColCtrl.text = cfg.hexColLetter;
    _boot();
  }

  Future<void> _boot() async {
    await cfg.load();
    await table.loadIfNeeded();
    await BurnHistory.instance.loadIfNeeded();
    if (!mounted) return;
    _snColCtrl.text = cfg.snColLetter;
    _hexColCtrl.text = cfg.hexColLetter;
    setState(() => _loading = false);
  }

  @override
  void dispose() {
    _snColCtrl.dispose();
    _hexColCtrl.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ── 入口 ──────────────────────────────────────────────────────
  void _openScan(BurnMode mode) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => BurnScanPage(profile: widget.profile, mode: mode),
      ),
    );
  }

  // ── 列配置 ────────────────────────────────────────────────────
  Future<void> _applyColumn({required bool isSn}) async {
    final ctrl = isSn ? _snColCtrl : _hexColCtrl;
    final idx = BurnConfig.letterToIndex(ctrl.text);
    if (idx < 0) {
      _toast('列号只能填 A~ZZ 的字母，比如 B、D、AA');
      ctrl.text = isSn ? cfg.snColLetter : cfg.hexColLetter;
      return;
    }
    await cfg.update((c) {
      if (isSn) {
        c.snCol = idx;
      } else {
        c.hexCol = idx;
      }
    });
    ctrl.text = BurnConfig.indexToLetter(idx);
    if (mounted) setState(() {});
    _toast(isSn
        ? 'SM 码已改为 ${BurnConfig.indexToLetter(idx)} 列'
        : 'HEX 已改为 ${BurnConfig.indexToLetter(idx)} 列');
  }

  // ── 表格 ──────────────────────────────────────────────────────
  Future<void> _importTable() async {
    try {
      final ok = await table.importFile();
      if (!mounted) return;
      if (ok) {
        _toast('导入成功：${table.rowCount} 行');
        setState(() {});
      }
    } catch (e) {
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导入失败'),
          content: Text('$e'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _resetTable() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复示例表格'),
        content: const Text('当前导入的表格会被换回内置示例表格，'
            '已烧录记录不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    table.useSample();
    if (mounted) setState(() {});
    _toast('已恢复示例表格（${table.rowCount} 行）');
  }

  // ── 服务 / 特征 ───────────────────────────────────────────────
  Future<void> _editUuid({
    required String title,
    required String current,
    required void Function(BurnConfig c, String v) apply,
  }) async {
    final ctrl = TextEditingController(text: current);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '完整 128 位 UUID',
            helperText: '改错了点下面「恢复默认」',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (value == null || value.isEmpty) return;
    await cfg.update((c) => apply(c, value.toLowerCase()));
    if (mounted) setState(() {});
    _toast('已保存');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.profile.displayName),
        backgroundColor: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: cs.outlineVariant),
        ),
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListenableBuilder(
                listenable: Listenable.merge([cfg, table, BurnHistory.instance]),
                builder: (context, _) => ListView(
                  padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
                  children: [
                    _SeriesHeader(profile: widget.profile),
                    _buildEntries(context, accent),
                    _buildColumns(context),
                    _buildTableCard(context),
                    _buildHistoryCard(context),
                    _buildUuids(context),
                    _buildAdvanced(context),
                    const SizedBox(height: 6),
                    Center(
                      child: Text(
                        '$kAppName v$kAppVersionName（build $kAppVersionCode）',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.outline),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  // ── ① 三个烧录入口 ────────────────────────────────────────────
  Widget _buildEntries(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return SectionCard(
      index: 1,
      title: '烧录方法',
      icon: Icons.memory,
      accent: accent,
      subtitle: '点哪个就按哪种方式烧，进去都是先搜蓝牙再连接',
      child: Column(
        children: [
          for (var i = 0; i < BurnMode.values.length; i++) ...[
            _EntryTile(
              index: i + 1,
              mode: BurnMode.values[i],
              accent: accent,
              onTap: () => _openScan(BurnMode.values[i]),
            ),
            if (i != BurnMode.values.length - 1)
              Divider(height: 1, color: cs.outlineVariant),
          ],
        ],
      ),
    );
  }

  // ── ② 列配置 ──────────────────────────────────────────────────
  Widget _buildColumns(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;

    return SectionCard(
      index: 2,
      title: '列配置',
      icon: Icons.view_column_outlined,
      accent: accent,
      subtitle: '同一张表格，两个入口各看各的列',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _ColField(
                  label: 'SM 码在第几列',
                  hint: '默认 B',
                  controller: _snColCtrl,
                  accent: accent,
                  onDone: () => _applyColumn(isSn: true),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ColField(
                  label: 'HEX 在第几列',
                  hint: '默认 D',
                  controller: _hexColCtrl,
                  accent: accent,
                  onDone: () => _applyColumn(isSn: false),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '表格烧录(SN) 取 ${cfg.snColLetter} 列，自己拼包（固定头 + SN）；'
            '表格烧录(HEX) 取 ${cfg.hexColLetter} 列，原样下发。',
            style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
          ),
        ],
      ),
    );
  }

  // ── ③ 表格 ────────────────────────────────────────────────────
  Widget _buildTableCard(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;
    final imported = cfg.tablePath.isNotEmpty;

    return SectionCard(
      index: 3,
      title: '表格',
      icon: Icons.table_chart_outlined,
      accent: accent,
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: cs.primaryContainer,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(
          '${table.rowCount} 行',
          style: theme.textTheme.labelSmall?.copyWith(
            color: cs.onPrimaryContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            table.name,
            style: theme.textTheme.bodyMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            imported ? cfg.tablePath : '内置示例表格（未导入生产表格）',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _importTable,
                  icon: const Icon(Icons.file_open_outlined, size: 18),
                  label: const Text('导入表格'),
                  style: FilledButton.styleFrom(backgroundColor: accent),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: _resetTable,
                child: const Text('恢复示例'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── ④ 烧录数据 ────────────────────────────────────────────────
  Widget _buildHistoryCard(BuildContext context) {
    final theme = Theme.of(context);
    final count = BurnHistory.instance.records.length;

    return SectionCard(
      index: 4,
      title: '烧录数据',
      icon: Icons.history,
      accent: widget.profile.accent,
      subtitle: '烧过的码会在这里留痕，表格里对应行标灰不再重复烧',
      child: Row(
        children: [
          Expanded(
            child: Text(
              count == 0 ? '还没有烧录记录' : '已烧录 $count 条',
              style: theme.textTheme.bodyMedium,
            ),
          ),
          FilledButton.tonalIcon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const BurnHistoryPage()),
              );
            },
            icon: const Icon(Icons.list_alt, size: 18),
            label: const Text('查看记录'),
          ),
        ],
      ),
    );
  }

  // ── ⑤ 服务和特征 ──────────────────────────────────────────────
  Widget _buildUuids(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;

    return SectionCard(
      index: 5,
      title: '服务和特征',
      icon: Icons.settings_bluetooth,
      accent: accent,
      subtitle: '默认 Nordic UART，一般不用改',
      child: Column(
        children: [
          _UuidLine(
            label: '服务',
            value: cfg.serviceUuid,
            onEdit: () => _editUuid(
              title: '修改服务 UUID',
              current: cfg.serviceUuid,
              apply: (c, v) => c.serviceUuid = v,
            ),
          ),
          _UuidLine(
            label: 'RX（发送）',
            value: cfg.writeUuid,
            onEdit: () => _editUuid(
              title: '修改 RX 特征 UUID',
              current: cfg.writeUuid,
              apply: (c, v) => c.writeUuid = v,
            ),
          ),
          _UuidLine(
            label: 'TX（通知）',
            value: cfg.notifyUuid,
            onEdit: () => _editUuid(
              title: '修改 TX 特征 UUID',
              current: cfg.notifyUuid,
              apply: (c, v) => c.notifyUuid = v,
            ),
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () async {
                await cfg.resetUuids();
                if (mounted) setState(() {});
                _toast('已恢复默认服务/特征');
              },
              icon: const Icon(Icons.restore, size: 17),
              label: const Text('恢复默认'),
            ),
          ),
          Text(
            cfg.serviceUuid.length >= 8
                ? '服务 ${cfg.serviceUuid.substring(0, 8)}… 通道'
                : '服务 ${cfg.serviceUuid}',
            style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
          ),
        ],
      ),
    );
  }

  // ── ⑥ 高级 ────────────────────────────────────────────────────
  Widget _buildAdvanced(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;

    return SectionCard(
      index: 6,
      title: '高级（指令）',
      icon: Icons.tune,
      accent: accent,
      subtitle: '默认值已按 T11 烧录协议写好，改错会导致烧不成功',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text('展开看指令 / 收发参数', style: theme.textTheme.bodyMedium),
            children: [
              _HexField(
                label: '固定头（SN 拼包用）',
                value: cfg.headerHex,
                onSaved: (v) => cfg.update((c) => c.headerHex = v),
                onDone: () => setState(() {}),
              ),
              _HexField(
                label: '结束指令（成功后发）',
                value: cfg.finishHex,
                onSaved: (v) => cfg.update((c) => c.finishHex = v),
                onDone: () => setState(() {}),
              ),
              _HexField(
                label: '成功回包',
                value: cfg.okReply,
                onSaved: (v) => cfg.update((c) => c.okReply = v),
                onDone: () => setState(() {}),
              ),
              _HexField(
                label: '失败回包',
                value: cfg.failReply,
                onSaved: (v) => cfg.update((c) => c.failReply = v),
                onDone: () => setState(() {}),
              ),
              Row(
                children: [
                  Expanded(
                    child: _NumField(
                      label: '每包字节',
                      value: cfg.chunkBytes,
                      accent: accent,
                      onSaved: (v) => cfg.update((c) => c.chunkBytes = v),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _NumField(
                      label: '等回包(ms)',
                      value: cfg.timeoutMs,
                      accent: accent,
                      onSaved: (v) => cfg.update((c) => c.timeoutMs = v),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _NumField(
                      label: '包间隔(ms)',
                      value: cfg.gapMs,
                      accent: accent,
                      onSaved: (v) => cfg.update((c) => c.gapMs = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () async {
                    await cfg.resetCommands();
                    if (mounted) setState(() {});
                    _toast('指令参数已恢复默认');
                  },
                  icon: const Icon(Icons.restore, size: 17),
                  label: const Text('恢复默认指令'),
                ),
              ),
            ],
          ),
          Text(
            'SN 拼包 = 固定头 + SN 的 ASCII；判定只比前 6 字节，分包回也能判。',
            style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 小部件
// ═══════════════════════════════════════════════════════════════════

class _SeriesHeader extends StatelessWidget {
  const _SeriesHeader({required this.profile});

  final SeriesProfile profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: profile.accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(profile.icon, color: profile.accent, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(profile.description, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 4),
                Text(
                  'SN 烧录 · 单个号码 / 表格(SN) / 表格(HEX)',
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({
    required this.index,
    required this.mode,
    required this.accent,
    required this.onTap,
  });

  final int index;
  final BurnMode mode;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final icon = switch (mode) {
      BurnMode.single => Icons.keyboard,
      BurnMode.tableSn => Icons.table_rows_outlined,
      BurnMode.tableHex => Icons.code,
    };

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
        child: Row(
          children: [
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(7),
              ),
              child: Text(
                '$index',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Icon(icon, size: 19, color: accent),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    mode.label,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    mode.hint,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.outline),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: accent.withValues(alpha: 0.8)),
          ],
        ),
      ),
    );
  }
}

class _ColField extends StatelessWidget {
  const _ColField({
    required this.label,
    required this.hint,
    required this.controller,
    required this.accent,
    required this.onDone,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final Color accent;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodySmall),
        const SizedBox(height: 5),
        TextField(
          controller: controller,
          textCapitalization: TextCapitalization.characters,
          textAlign: TextAlign.center,
          maxLength: 2,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          decoration: InputDecoration(
            hintText: hint,
            counterText: '',
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(
                color: accent.withValues(alpha: 0.35),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: accent, width: 1.6),
            ),
          ),
          onSubmitted: (_) => onDone(),
          onTapOutside: (_) {
            FocusScope.of(context).unfocus();
            onDone();
          },
        ),
      ],
    );
  }
}

class _UuidLine extends StatelessWidget {
  const _UuidLine({
    required this.label,
    required this.value,
    required this.onEdit,
  });

  final String label;
  final String value;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 72,
            child: Text(label, style: theme.textTheme.bodySmall),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          TextButton(
            onPressed: onEdit,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('修改'),
          ),
        ],
      ),
    );
  }
}

class _HexField extends StatefulWidget {
  const _HexField({
    required this.label,
    required this.value,
    required this.onSaved,
    required this.onDone,
  });

  final String label;
  final String value;
  final void Function(String v) onSaved;
  final VoidCallback onDone;

  @override
  State<_HexField> createState() => _HexFieldState();
}

class _HexFieldState extends State<_HexField> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.value);

  @override
  void didUpdateWidget(covariant _HexField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外面点了「恢复默认」→ 把输入框拉回默认值
    if (widget.value != oldWidget.value && _ctrl.text != widget.value) {
      _ctrl.text = widget.value;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _commit() {
    final v = _ctrl.text.trim();
    if (v.isEmpty) return;
    widget.onSaved(v);
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.label, style: theme.textTheme.bodySmall),
          const SizedBox(height: 4),
          TextField(
            controller: _ctrl,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              helperText: null,
            ),
            onSubmitted: (_) => _commit(),
            onTapOutside: (_) {
              FocusScope.of(context).unfocus();
              _commit();
            },
          ),
        ],
      ),
    );
  }
}

class _NumField extends StatefulWidget {
  const _NumField({
    required this.label,
    required this.value,
    required this.accent,
    required this.onSaved,
  });

  final String label;
  final int value;
  final Color accent;
  final void Function(int v) onSaved;

  @override
  State<_NumField> createState() => _NumFieldState();
}

class _NumFieldState extends State<_NumField> {
  late final TextEditingController _ctrl =
      TextEditingController(text: '${widget.value}');

  @override
  void didUpdateWidget(covariant _NumField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && _ctrl.text != '${widget.value}') {
      _ctrl.text = '${widget.value}';
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _commit() {
    final v = int.tryParse(_ctrl.text.trim());
    if (v == null || v <= 0) {
      _ctrl.text = '${widget.value}';
      return;
    }
    widget.onSaved(v);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.label, style: theme.textTheme.bodySmall),
        const SizedBox(height: 4),
        TextField(
          controller: _ctrl,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          onSubmitted: (_) => _commit(),
          onTapOutside: (_) {
            FocusScope.of(context).unfocus();
            _commit();
          },
        ),
      ],
    );
  }
}
