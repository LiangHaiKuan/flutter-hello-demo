import 'dart:io';

import 'package:flutter/material.dart';

import '../burn/burn_config.dart';
import '../burn/burn_history.dart';
import '../burn/burn_mode.dart';
import '../burn/burn_table.dart';
import '../config/app_meta.dart';
import '../series/series_profile.dart';
import 'burn_history_page.dart';
import 'burn_log_page.dart';
import 'burn_scan_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 二楼：某个系列的烧录首页。
///
/// 布局（照旧 uni app 的配置页，⑤⑥ 合成一张卡）：
///   ① 烧录方法（本系列有哪些入口，由 [SeriesSpec.entries] 决定）
///   ② 列配置（码列 / 整包列）
///   ③ 表格（表格名 + 行数 + 路径 + 导入）
///   ④ 烧录数据（历史记录）
///   ⑤ 服务与指令（服务/特征 + 指令参数，合并成一张卡）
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

  /// ⑤ 服务与指令默认锁死：现场手滑改个 UUID / 指令头，整条线都烧不成功。
  /// 想改先点右上角的锁。
  bool _unlocked = false;

  BurnConfig get cfg => BurnConfig.instance;
  BurnTable get table => BurnTable.instance;
  SeriesSpec get spec => widget.profile.spec;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await cfg.activate(widget.profile.id, spec);
    await table.loadIfNeeded(widget.profile.id, spec);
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
      _toast('列号只能填 A~ZZ 的字母，比如 B、D、F');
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
    _toast('${isSn ? spec.snColLabel : spec.hexColLabel} 已改为 '
        '${BurnConfig.indexToLetter(idx)} 列');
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

  // ── 服务 / 指令 ───────────────────────────────────────────────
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
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            tooltip: '烧录日志（排查偶发失败用）',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const BurnLogPage()),
              );
            },
            icon: const Icon(Icons.receipt_long),
          ),
          IconButton(
            tooltip: '烧录记录',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const BurnHistoryPage()),
              );
            },
            icon: const Icon(Icons.history),
          ),
        ],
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
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                  children: [
                    _Header(profile: widget.profile),
                    _Panel(
                      index: 1,
                      title: '烧录方法',
                      subtitle: '点一个入口 → 搜蓝牙 → 连上就进对应界面',
                      accent: accent,
                      child: Column(
                        children: [
                          for (var i = 0; i < spec.entries.length; i++) ...[
                            _EntryTile(
                              mode: spec.entries[i],
                              accent: accent,
                              onTap: () => _openScan(spec.entries[i]),
                            ),
                            if (i != spec.entries.length - 1)
                              const SizedBox(height: 8),
                          ],
                        ],
                      ),
                    ),
                    _Panel(
                      index: 2,
                      title: '列配置',
                      subtitle: '同一张表格，各入口取各自的列',
                      accent: accent,
                      child: _buildColumns(context),
                    ),
                    _Panel(
                      index: 3,
                      title: '表格',
                      accent: accent,
                      trailing: _Pill(
                        text: '${table.rowCount} 行',
                        color: accent,
                      ),
                      child: _buildTableCard(context),
                    ),
                    _Panel(
                      index: 4,
                      title: '烧录数据',
                      accent: accent,
                      child: _buildHistoryCard(context),
                    ),
                    // ⑤⑥ 合并：服务和特征 + 高级指令 在一张卡里
                    _Panel(
                      index: 5,
                      title: '服务与指令',
                      subtitle: _unlocked
                          ? '已解锁：可改 UUID / 指令参数，改错了点「恢复默认」'
                          : '默认已锁：现场不用动，需要改先点右上角的锁',
                      accent: accent,
                      trailing: IconButton(
                        tooltip: _unlocked ? '锁定（禁止修改）' : '解锁后才能修改',
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            setState(() => _unlocked = !_unlocked),
                        icon: Icon(
                          _unlocked ? Icons.lock_open : Icons.lock_outline,
                          size: 20,
                          color: _unlocked ? accent : cs.outline,
                        ),
                      ),
                      child: _buildUuidAndCommands(context),
                    ),
                    const SizedBox(height: 4),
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

  // ── ② 列配置 ──────────────────────────────────────────────────
  Widget _buildColumns(BuildContext context) {
    final accent = widget.profile.accent;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 老布局：左右两栏，标题在上、输入框在下；框做小一点，不抢眼
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _ColField(
                label: spec.snColLabel,
                hint: cfg.snColLetter,
                controller: _snColCtrl,
                accent: accent,
                onDone: () => _applyColumn(isSn: true),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _ColField(
                label: spec.hexColLabel,
                hint: cfg.hexColLetter,
                controller: _hexColCtrl,
                accent: accent,
                onDone: () => _applyColumn(isSn: false),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _ColStat(
          label: '${spec.snColLabel.replaceAll('在第几列', '')}取 ${cfg.snColLetter} 列',
          count: table.fillCountOf(cfg.snCol),
          total: table.rowCount,
        ),
        const SizedBox(height: 4),
        _ColStat(
          label: '${spec.hexColLabel.replaceAll('在第几列', '')}取 ${cfg.hexColLetter} 列',
          count: table.fillCountOf(cfg.hexCol),
          total: table.rowCount,
        ),
      ],
    );
  }

  // ── ③ 表格 ────────────────────────────────────────────────────
  Widget _buildTableCard(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;
    final imported = cfg.tablePath.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          table.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          imported
              ? '已复制到应用目录：${_fileNameOf(cfg.tablePath)}'
              : '内置示例表格（未导入生产表格）',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _importTable,
                icon: const Icon(Icons.file_open_outlined, size: 18),
                label: const Text('导入表格'),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  minimumSize: const Size(0, 46),
                ),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton(
              onPressed: _resetTable,
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
              child: const Text('恢复示例'),
            ),
          ],
        ),
      ],
    );
  }

  static String _fileNameOf(String path) {
    final i = path.lastIndexOf(Platform.pathSeparator);
    return i < 0 ? path : path.substring(i + 1);
  }

  // ── ④ 烧录数据 ────────────────────────────────────────────────
  Widget _buildHistoryCard(BuildContext context) {
    final theme = Theme.of(context);
    // 只数本系列的记录（自营 / T11 各记各的）
    final count = BurnHistory.instance.seriesRecords.length;

    return Row(
      children: [
        Expanded(
          child: Text(
            count == 0 ? '还没有烧录记录' : '已烧录 $count 条（烧过的行会标灰）',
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
    );
  }

  // ── ⑤ 服务与指令（原⑤⑥合并）─────────────────────────────────
  Widget _buildUuidAndCommands(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;
    final isSignature = spec.judge == ReplyJudge.signature;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('服务 / 特征',
            style: theme.textTheme.labelMedium?.copyWith(color: cs.outline)),
        const SizedBox(height: 8),
        _UuidLine(
          label: '服务',
          value: cfg.serviceUuid,
          enabled: _unlocked,
          onEdit: () => _editUuid(
            title: '修改服务 UUID',
            current: cfg.serviceUuid,
            apply: (c, v) => c.serviceUuid = v,
          ),
        ),
        _UuidLine(
          label: 'RX 发送',
          value: cfg.writeUuid,
          enabled: _unlocked,
          onEdit: () => _editUuid(
            title: '修改 RX 特征 UUID',
            current: cfg.writeUuid,
            apply: (c, v) => c.writeUuid = v,
          ),
        ),
        _UuidLine(
          label: 'TX 通知',
          value: cfg.notifyUuid,
          enabled: _unlocked,
          onEdit: () => _editUuid(
            title: '修改 TX 特征 UUID',
            current: cfg.notifyUuid,
            apply: (c, v) => c.notifyUuid = v,
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _unlocked
                ? () async {
                    await cfg.resetUuids();
                    if (mounted) setState(() {});
                    _toast('已恢复默认服务/特征（Nordic UART）');
                  }
                : null,
            icon: const Icon(Icons.restore, size: 17),
            label: const Text('恢复默认通道'),
          ),
        ),
        Divider(height: 20, color: cs.outlineVariant),
        // ── 指令参数（折叠，默认收起）──
        Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(top: 2),
            shape: const Border(),
            collapsedShape: const Border(),
            leading: Icon(
              _unlocked ? Icons.tune : Icons.lock_outline,
              size: 19,
              color: _unlocked ? accent : cs.outline,
            ),
            title: Text('指令参数（高级）', style: theme.textTheme.bodyMedium),
            subtitle: Text(
              (_unlocked ? '' : '已锁定 · ') +
                  (isSignature
                      ? '回包签名判定 · 超时 ${cfg.timeoutMs ~/ 1000}s'
                      : '短包整段相等判定 · 超时 ${cfg.timeoutMs ~/ 1000}s'),
              style: theme.textTheme.labelSmall?.copyWith(color: cs.outline),
            ),
            children: [
              _HexField(
                label: spec.headerHex.isEmpty
                    ? '固定头（本系列不拼包，留空）'
                    : '固定头（拼包用）',
                value: cfg.headerHex,
                enabled: _unlocked,
                onSaved: (v) => cfg.update((c) => c.headerHex = v),
                onDone: () => setState(() {}),
              ),
              _HexField(
                label: spec.finishHex.isEmpty
                    ? '结束指令（本系列不发，留空）'
                    : '结束指令（成功后发）',
                value: cfg.finishHex,
                enabled: _unlocked,
                onSaved: (v) => cfg.update((c) => c.finishHex = v),
                onDone: () => setState(() {}),
              ),
              _HexField(
                label: '成功回包',
                value: cfg.okReply,
                enabled: _unlocked,
                onSaved: (v) => cfg.update((c) => c.okReply = v),
                onDone: () => setState(() {}),
              ),
              _HexField(
                label: '失败回包',
                value: cfg.failReply,
                enabled: _unlocked,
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
                      enabled: _unlocked,
                      onSaved: (v) => cfg.update((c) => c.chunkBytes = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _NumField(
                      label: '等回包(ms)',
                      value: cfg.timeoutMs,
                      accent: accent,
                      enabled: _unlocked,
                      onSaved: (v) => cfg.update((c) => c.timeoutMs = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _NumField(
                      label: '包间隔(ms)',
                      value: cfg.gapMs,
                      accent: accent,
                      enabled: _unlocked,
                      onSaved: (v) => cfg.update((c) => c.gapMs = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _NumField(
                      label: '最少等(ms)',
                      value: cfg.minWaitMs,
                      accent: accent,
                      enabled: _unlocked,
                      onSaved: (v) => cfg.update((c) => c.minWaitMs = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _unlocked
                      ? () async {
                          await cfg.resetCommands();
                          if (mounted) setState(() {});
                          _toast('指令参数已恢复本系列默认值');
                        }
                      : null,
                  icon: const Icon(Icons.restore, size: 17),
                  label: const Text('恢复默认指令'),
                ),
              ),
            ],
          ),
        ),
        Text(
          isSignature
              ? 'SN 拼包 = 固定头 + SN 的 ASCII；判定只看回包前 6 字节，分包回也能判。'
              : '整包来自表格现成的列，原样下发；判定要求短包累积整段等于 '
                  '${cfg.okReply}，长包不参与判定（同旧版 App）。',
          style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 小部件
// ═══════════════════════════════════════════════════════════════════

/// 系列头卡：一眼看出「这是哪个系列 + 用的是什么协议」。
class _Header extends StatelessWidget {
  const _Header({required this.profile});

  final SeriesProfile profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = profile.accent;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 15),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.14),
            accent.withValues(alpha: 0.04),
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: accent.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(profile.icon, color: Colors.white, size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      profile.displayName,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        profile.tag,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  profile.spec.protocolHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 统一的容器卡（取代原来的 SectionCard）。
class _Panel extends StatelessWidget {
  const _Panel({
    required this.index,
    required this.title,
    required this.child,
    required this.accent,
    this.subtitle,
    this.trailing,
  });

  final int index;
  final String title;
  final Widget child;
  final Color accent;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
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
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 5),
            Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
          ],
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall
            ?.copyWith(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// 一个烧录入口的大行卡（现场戴手套也能点）。
class _EntryTile extends StatelessWidget {
  const _EntryTile({
    required this.mode,
    required this.accent,
    required this.onTap,
  });

  final BurnMode mode;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final icon = switch (mode) {
      BurnMode.single => Icons.keyboard_alt_outlined,
      BurnMode.tableSn => Icons.table_rows_outlined,
      BurnMode.tableHex => Icons.code,
      BurnMode.tableRaw => Icons.grid_on,
      BurnMode.lookup => Icons.qr_code_scanner,
    };

    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          // 填色 + 实边框：现场在强光下也能一眼看出这是「可以点的入口」
          gradient: LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              accent.withValues(alpha: 0.22),
              accent.withValues(alpha: 0.09),
            ],
          ),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: accent.withValues(alpha: 0.55), width: 1.2),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(13),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, size: 21, color: Colors.white),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        mode.label,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        mode.hint,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: accent, size: 24),
              ],
            ),
          ),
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
    final cs = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(color: cs.outline),
        ),
        const SizedBox(height: 5),
        // 小方框就够了：一个列字母，框大了反而占地方
        SizedBox(
          width: 66,
          height: 38,
          child: TextField(
            controller: controller,
            textCapitalization: TextCapitalization.characters,
            textAlign: TextAlign.center,
            textAlignVertical: TextAlignVertical.center,
            maxLength: 2,
            style: TextStyle(
              fontSize: 15,
              height: 1.0,
              fontWeight: FontWeight.w700,
              color: accent,
            ),
            decoration: InputDecoration(
              hintText: hint,
              counterText: '',
              isDense: true,
              filled: true,
              fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.45),
              contentPadding: EdgeInsets.zero,
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(9),
                borderSide: BorderSide(color: accent.withValues(alpha: 0.4)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(9),
                borderSide: BorderSide(color: accent, width: 1.6),
              ),
            ),
            onSubmitted: (_) => onDone(),
            onTapOutside: (_) {
              FocusScope.of(context).unfocus();
              onDone();
            },
          ),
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
    this.enabled = true,
  });

  final String label;
  final String value;
  final VoidCallback onEdit;

  /// false = 锁着，不给改。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          SizedBox(
            width: 56,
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
                fontSize: 11,
              ),
            ),
          ),
          TextButton(
            onPressed: enabled ? onEdit : null,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(enabled ? '修改' : '已锁'),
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
    this.enabled = true,
  });

  final String label;
  final String value;
  final void Function(String v) onSaved;
  final VoidCallback onDone;

  /// false = 锁着（只读，改不了）。
  final bool enabled;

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
    widget.onSaved(v);
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final locked = !widget.enabled;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(widget.label, style: theme.textTheme.bodySmall),
              if (locked) ...[
                const SizedBox(width: 4),
                Icon(Icons.lock_outline, size: 12, color: cs.outline),
              ],
            ],
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _ctrl,
            enabled: widget.enabled,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 13,
              color: locked ? cs.onSurfaceVariant : cs.onSurface,
            ),
            decoration: InputDecoration(
              isDense: true,
              hintText: '留空 = 不用',
              filled: true,
              fillColor: locked
                  ? cs.surfaceContainerHighest.withValues(alpha: 0.5)
                  : null,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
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
      ),
    );
  }
}

/// 「X 列」+ 该列有数据的行数（0 行时标红，一眼看出列号配错了）。
class _ColStat extends StatelessWidget {
  const _ColStat({
    required this.label,
    required this.count,
    required this.total,
  });

  final String label;
  final int count;
  final int total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final bad = count == 0;

    return Row(
      children: [
        Icon(
          bad ? Icons.error_outline : Icons.check_circle_outline,
          size: 14,
          color: bad ? cs.error : Colors.green.shade600,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            bad
                ? '$label —— 这一列全是空的'
                : '$label —— 有 $count / $total 行数据',
            style: theme.textTheme.bodySmall?.copyWith(
              color: bad ? cs.error : cs.outline,
            ),
          ),
        ),
      ],
    );
  }
}

class _NumField extends StatefulWidget {
  const _NumField({
    required this.label,
    required this.value,
    required this.accent,
    required this.onSaved,
    this.enabled = true,
  });

  final String label;
  final int value;
  final Color accent;
  final void Function(int v) onSaved;

  /// false = 锁着（只读，改不了）。
  final bool enabled;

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
    if (v == null || v < 0) {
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
        Text(
          widget.label,
          style: theme.textTheme.labelSmall,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _ctrl,
          enabled: widget.enabled,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            isDense: true,
            filled: !widget.enabled,
            fillColor: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.5),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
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
