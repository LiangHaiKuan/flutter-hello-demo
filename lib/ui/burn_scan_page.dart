import 'package:flutter/material.dart';

import '../ble/ble_link.dart';
import '../ble/ble_permissions.dart';
import '../ble/ble_scan.dart';
import '../burn/burn_config.dart';
import '../burn/burn_mode.dart';
import '../series/series_profile.dart';
import 'single_burn_page.dart';
import 'table_burn_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 三楼：蓝牙搜索页（三个入口共用）。
///
/// 照旧 uni app 的搜索页：
///   搜索过滤（名称包含 + 信号下限）→ 开始/停止 → 设备列表 → 连接
/// 连上之后按入口跳对应的烧录界面：
///   单个号码 → [SingleBurnPage]
///   表格 SN / HEX → [TableBurnPage]
/// ═══════════════════════════════════════════════════════════════════
class BurnScanPage extends StatefulWidget {
  const BurnScanPage({
    super.key,
    required this.profile,
    required this.mode,
    this.successMessage,
  });

  final SeriesProfile profile;
  final BurnMode mode;

  /// 上一次烧录成功后带回来的提示（进页面就弹）。
  final String? successMessage;

  @override
  State<BurnScanPage> createState() => _BurnScanPageState();
}

class _BurnScanPageState extends State<BurnScanPage> {
  late final BleScanController _scan = BleScanController(widget.profile);
  late final TextEditingController _nameCtrl;
  BleLink? _link;
  bool _connecting = false;
  bool _handedOver = false;

  BurnConfig get cfg => BurnConfig.instance;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: cfg.nameKeyword);
    _boot();
  }

  Future<void> _boot() async {
    await cfg.activate(widget.profile.id, widget.profile.spec);
    if (!mounted) return;
    _nameCtrl.text = cfg.nameKeyword;
    _scan.setFilter(nameKeyword: cfg.nameKeyword, minRssi: cfg.minRssi);
    _link = BleLink(
      widget.profile,
      protocol: SeriesProtocol(
        serviceUuid: cfg.serviceUuid,
        writeCharUuid: cfg.writeUuid,
        notifyCharUuid: cfg.notifyUuid,
      ),
      // 现场配了 UUID 就必须按它来：找不到就报「无法找到该服务和特征」
      strictChannels: true,
    );
    setState(() {});
    await _scan.start();
    if (!mounted) return;
    final msg = widget.successMessage;
    if (msg != null && msg.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showSuccess(msg));
    }
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(Icons.check_circle, color: Colors.green.shade600, size: 40),
        title: const Text('烧录成功'),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('继续烧下一台'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _scan.dispose();
    // 连接成功后 link 交给烧录页，这里不能顺手 dispose 掉
    if (!_handedOver) _link?.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleScan() async {
    if (_scan.scanning) {
      await _scan.stop();
    } else {
      await _scan.start();
    }
  }

  Future<void> _applyFilter({String? name, int? rssi}) async {
    _scan.setFilter(
      nameKeyword: name ?? _nameCtrl.text,
      minRssi: rssi ?? _scan.minRssi,
    );
    await cfg.update((c) {
      c.nameKeyword = _nameCtrl.text.trim();
      c.minRssi = rssi ?? c.minRssi;
    });
  }

  Future<void> _connect(ScanCandidate candidate) async {
    final link = _link;
    if (link == null || _connecting) return;
    setState(() => _connecting = true);
    await _scan.stop();
    final ok = await link.connect(candidate.device);
    if (!mounted) return;
    setState(() => _connecting = false);
    if (!ok) {
      final err = link.error ?? '连接失败';
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('连接失败'),
          content: Text(err),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      await _scan.start();
      return;
    }

    _handedOver = true;
    final isInputMode =
        widget.mode == BurnMode.single || widget.mode == BurnMode.lookup;
    final next = isInputMode
        ? SingleBurnPage(
            profile: widget.profile,
            link: link,
            mode: widget.mode,
            deviceName: candidate.displayName,
          )
        : TableBurnPage(
            profile: widget.profile,
            link: link,
            mode: widget.mode,
            deviceName: candidate.displayName,
          );
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => next),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.profile.accent;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('蓝牙搜索'),
            Text(
              widget.mode.label,
              style: theme.textTheme.labelSmall?.copyWith(color: cs.outline),
            ),
          ],
        ),
        backgroundColor: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: cs.outlineVariant),
        ),
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([_scan, if (_link != null) _link!]),
          builder: (context, _) => ListView(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
            children: [
              _buildFilterCard(context, accent),
              _buildListCard(context, accent),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterCard(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final scanning = _scan.scanning;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('搜索过滤',
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          TextField(
            controller: _nameCtrl,
            decoration: InputDecoration(
              labelText: widget.profile.spec.nameKeyword.isEmpty
                  ? '名称包含（留空 = 列出全部设备）'
                  : '名称包含（默认 ${widget.profile.spec.nameKeyword}）',
              isDense: true,
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              suffixIcon: IconButton(
                icon: const Icon(Icons.check, size: 18),
                onPressed: () => _applyFilter(name: _nameCtrl.text),
              ),
            ),
            onSubmitted: (v) => _applyFilter(name: v),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                '信号 ≥ ${_scan.minRssi} dBm',
                style: theme.textTheme.bodySmall,
              ),
              Expanded(
                child: Slider(
                  value: _scan.minRssi.toDouble(),
                  min: -100,
                  max: -20,
                  divisions: 80,
                  activeColor: accent,
                  label: '${_scan.minRssi} dBm',
                  onChanged: (v) =>
                      _scan.setFilter(minRssi: v.round()),
                  onChangeEnd: (v) => _applyFilter(rssi: v.round()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _connecting ? null : _toggleScan,
                  icon: Icon(scanning ? Icons.stop : Icons.search, size: 18),
                  label: Text(scanning ? '停止搜索' : '开始搜索'),
                  style: FilledButton.styleFrom(backgroundColor: accent),
                ),
              ),
              if (_connecting) ...[
                const SizedBox(width: 12),
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text('连接中…', style: theme.textTheme.bodySmall),
              ],
            ],
          ),
          if (_scan.error != null) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.errorContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _scan.error!,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.onErrorContainer),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      if (_scan.permission.canOpenSettings)
                        FilledButton.tonal(
                          onPressed: BlePermissions.openSettings,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          child: const Text('去系统设置'),
                        ),
                      if (_scan.permission.canOpenSettings)
                        const SizedBox(width: 8),
                      TextButton(
                        onPressed: () => _scan.start(),
                        child: Text(_scan.permission.locationServiceOff
                            ? '我打开了定位，再试一次'
                            : '重新检查权限'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildListCard(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final list = _scan.candidates;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('设备列表（${list.length}）',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              if (_scan.scanning)
                Text('搜索中…',
                    style: theme.textTheme.bodySmall?.copyWith(color: accent)),
            ],
          ),
          const SizedBox(height: 8),
          if (list.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 26),
              child: Center(
                child: Text(
                  _scan.scanning
                      ? '正在按「${_scan.activeRule.description}」筛选…'
                      : '暂无符合条件的设备，点「开始搜索」',
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            for (final c in list)
              _DeviceTile(
                candidate: c,
                accent: accent,
                onConnect: _connecting ? null : () => _connect(c),
              ),
        ],
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.candidate,
    required this.accent,
    required this.onConnect,
  });

  final ScanCandidate candidate;
  final Color accent;
  final VoidCallback? onConnect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final weak = candidate.rssi <= -80;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Row(
        children: [
          Icon(
            weak ? Icons.signal_cellular_alt_1_bar : Icons.signal_cellular_alt,
            size: 17,
            color: weak ? cs.outline : accent,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  candidate.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  '${candidate.mac} · ${candidate.rssi} dBm',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: candidate.rssi >= -65
                        ? Colors.green.shade700
                        : cs.outline,
                  ),
                ),
              ],
            ),
          ),
          FilledButton(
            onPressed: onConnect,
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              minimumSize: const Size(64, 34),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            child: const Text('连接'),
          ),
        ],
      ),
    );
  }
}
