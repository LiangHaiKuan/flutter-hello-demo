import 'package:flutter/material.dart';

import '../ble/ble_link.dart';
import '../ble/ble_scan.dart';
import '../scan_input/scan_input.dart';
import '../series/series_profile.dart';
import 'series_panel_registry.dart';
import 'widgets/section_card.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 系列工作台 —— 每个系列进来都是这三层结构，装修内容不同：
///
///   ① 扫码输入   ← 确定的：黑箱扫码模块，返回一行一个码
///   ② 蓝牙连接   ← 确定的：按本系列广播规则找人，按统一协议建通道
///   ③ 业务区     ← 待装修：走 `series_panel_registry.dart` 挂各系列业务
///
/// ①② 是楼体，任何系列都不用改；③ 是房间，各装各的。
/// ═══════════════════════════════════════════════════════════════════
class SeriesWorkbenchPage extends StatefulWidget {
  const SeriesWorkbenchPage({super.key, required this.profile});

  final SeriesProfile profile;

  @override
  State<SeriesWorkbenchPage> createState() => _SeriesWorkbenchPageState();
}

class _SeriesWorkbenchPageState extends State<SeriesWorkbenchPage> {
  late final BleScanController _scan;
  late final BleLink _link;

  List<String>? _codes;
  bool _busy = false;

  SeriesProfile get profile => widget.profile;

  @override
  void initState() {
    super.initState();
    _scan = BleScanController(profile);
    _link = BleLink(profile);
  }

  @override
  void dispose() {
    _scan.dispose();
    _link.dispose();
    super.dispose();
  }

  // ── ① 扫码输入 ────────────────────────────────────────────────
  Future<void> _openScanInput() async {
    final codes = await ScanInput.open(context);
    if (codes == null || !mounted) return;
    setState(() => _codes = codes);
  }

  // ── ② 蓝牙连接 ────────────────────────────────────────────────
  Future<void> _toggleScan() async {
    if (_scan.scanning) {
      await _scan.stop();
    } else {
      await _scan.start();
    }
  }

  Future<void> _connectCandidate(ScanCandidate candidate) async {
    await _scan.stop();
    final ok = await _link.connect(candidate.device);
    if (!mounted) return;
    _toast(ok ? '已连接 ${candidate.displayName}' : (_link.error ?? '连接失败'));
  }

  /// 按码找人：用扫码结果生成过滤规则 → 等第一台匹配 → 连上。
  Future<void> _connectByCode(String code) async {
    setState(() => _busy = true);
    await _scan.start(code: code);
    final hit = await _scan.waitForFirstMatch(const Duration(seconds: 15));
    await _scan.stop();
    if (!mounted) return;
    if (hit == null) {
      setState(() => _busy = false);
      _toast('15 秒内没找到与「$code」匹配的设备，检查设备是否开机/在附近');
      return;
    }
    final ok = await _link.connect(hit.device);
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(ok ? '已连接 ${hit.displayName}' : (_link.error ?? '连接失败'));
  }

  Future<void> _disconnect() async {
    await _link.disconnect();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(profile.displayName),
        backgroundColor: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: cs.outlineVariant),
        ),
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([_scan, _link]),
          builder: (context, _) {
            final panel = buildSeriesPanel(
              context,
              SeriesSession(
                profile: profile,
                codes: _codes ?? const <String>[],
                link: _link,
              ),
            );
            return ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
              children: [
                _SeriesHeader(profile: profile),
                _buildScanSection(context),
                _buildBleSection(context),
                _buildBusinessSection(context, panel),
              ],
            );
          },
        ),
      ),
    );
  }

  // ── ① 容器 ────────────────────────────────────────────────────
  Widget _buildScanSection(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final codes = _codes;
    final firstCode = (codes == null || codes.isEmpty) ? null : codes.first;

    return SectionCard(
      index: 1,
      title: '扫码输入',
      icon: Icons.qr_code_scanner,
      accent: profile.accent,
      subtitle: profile.routingHint,
      trailing: codes == null
          ? null
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: cs.primaryContainer,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                '${codes.length} 条',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              FilledButton.icon(
                onPressed: _openScanInput,
                icon: const Icon(Icons.qr_code_scanner, size: 18),
                label: const Text('扫码输入'),
                style: FilledButton.styleFrom(
                  backgroundColor: profile.accent,
                ),
              ),
              const SizedBox(width: 10),
              if (codes != null)
                TextButton.icon(
                  onPressed: () => setState(() => _codes = null),
                  icon: const Icon(Icons.clear, size: 16),
                  label: const Text('清除'),
                ),
            ],
          ),
          if (codes == null) ...[
            const SizedBox(height: 8),
            Text(
              '点上面的按钮进扫码页，扫完返回一串码（一行一个）。',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
          ] else if (codes.isEmpty) ...[
            const SizedBox(height: 8),
            Text('扫码返回空结果',
                style: theme.textTheme.bodySmall?.copyWith(color: cs.outline)),
          ] else ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: SelectableText(
                codes.take(20).join('\n') +
                    (codes.length > 20 ? '\n… 还有 ${codes.length - 20} 条' : ''),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              ),
            ),
            if (profile.codeMode != SeriesCodeMode.noCode && firstCode != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _connectByCode(firstCode),
                  icon: _busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link, size: 18),
                  label: Text(_busy ? '正在找设备…' : '按第一个码连接'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: profile.accent,
                    side: BorderSide(color: profile.accent),
                  ),
                ),
              ),
          ],
          if (profile.codeMode == SeriesCodeMode.noCode) ...[
            const SizedBox(height: 8),
            Text(
              '本系列没有 SM 码，直接在第 ② 步扫描勾选即可。',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
          ],
        ],
      ),
    );
  }

  // ── ② 容器 ────────────────────────────────────────────────────
  Widget _buildBleSection(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final link = _link;
    final scanning = _scan.scanning;
    final candidates = _scan.candidates;
    final detail = link.isReady
        ? ' · 服务 ${link.serviceCount} 个 · 写${link.hasWriteChannel ? "✓" : "✗"}'
            ' 收${link.hasNotifyChannel ? "✓" : "✗"}'
        : '';
    final statusLine = link.device == null
        ? link.statusText
        : '${link.statusText} · ${link.deviceName} · ${link.deviceMac}$detail';

    return SectionCard(
      index: 2,
      title: '蓝牙连接',
      icon: Icons.bluetooth,
      accent: profile.accent,
      subtitle: '当前过滤：${_scan.activeRule.description}',
      trailing: _StateDot(state: link.state),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 状态行
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(
                  link.isReady ? Icons.check_circle : Icons.info_outline,
                  size: 16,
                  color: link.isReady ? Colors.green.shade600 : cs.outline,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    statusLine,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),

          if (_scan.error != null) ...[
            const SizedBox(height: 8),
            Text(
              _scan.error!,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: cs.error),
            ),
          ],
          if (link.error != null) ...[
            const SizedBox(height: 6),
            Text(
              link.error!,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
            ),
          ],

          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: link.isReady ? null : _toggleScan,
                  icon: Icon(
                    scanning ? Icons.stop : Icons.search,
                    size: 18,
                  ),
                  label: Text(scanning ? '停止扫描' : '扫描附近设备'),
                  style: FilledButton.styleFrom(
                    backgroundColor: profile.accent,
                  ),
                ),
              ),
              if (link.device != null) ...[
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: _disconnect,
                  icon: const Icon(Icons.link_off, size: 18),
                  label: const Text('断开'),
                ),
              ],
            ],
          ),

          if (link.isReady) ...[
            const SizedBox(height: 10),
            Text(
              '通道已建好，业务区可以直接调用 write() / inbound 收发数据。',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
          ],

          if (!link.isReady && candidates.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final c in candidates.take(30))
              _CandidateTile(
                candidate: c,
                accent: profile.accent,
                onConnect: () => _connectCandidate(c),
              ),
            if (candidates.length > 30)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '还有 ${candidates.length - 30} 台未显示，靠近设备或提高信号门槛可缩小范围',
                  style:
                      theme.textTheme.bodySmall?.copyWith(color: cs.outline),
                ),
              ),
          ] else if (!link.isReady && scanning) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text('正在按本系列规则筛选广播包…',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.outline)),
              ],
            ),
          ] else if (!link.isReady) ...[
            const SizedBox(height: 10),
            Text(
              '还没有扫到符合规则的设备。确认设备已开机、在 1~2 米内，再点扫描。',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
          ],
        ],
      ),
    );
  }

  // ── ③ 容器 ────────────────────────────────────────────────────
  Widget _buildBusinessSection(BuildContext context, Widget? panel) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (panel != null) {
      return SectionCard(
        index: 3,
        title: '业务区',
        icon: Icons.construction,
        accent: profile.accent,
        child: panel,
      );
    }

    return SectionCard(
      index: 3,
      title: '业务区（待装修）',
      icon: Icons.construction,
      accent: cs.outline,
      dashed: true,
      subtitle: '底座已经到位，这里留给「${profile.displayName}」自己的活',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.outlineVariant,
                style: BorderStyle.solid,
              ),
            ),
            child: Column(
              children: [
                Icon(Icons.space_dashboard_outlined,
                    size: 30, color: cs.outlineVariant),
                const SizedBox(height: 8),
                Text('这块区域还没有装修',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: cs.outline)),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '装修方式：在 lib/ui/series_panel_registry.dart 里给 '
            "「${profile.id}」加一个 case，返回你自己的界面；"
            '能拿到 session.codes（扫码结果）和 session.link（已连好的通道）。',
            style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
          ),
        ],
      ),
    );
  }
}

/// 系列说明条（工作台最上面）。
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
                Text(
                  profile.description,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  '扫码输入 + 蓝牙连接 为共用底座 · 连上后走 '
                  '${profile.protocol.serviceUuid.substring(0, 8)}… 通道',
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

/// 连接状态小圆点。
class _StateDot extends StatelessWidget {
  const _StateDot({required this.state});

  final BleLinkState state;

  @override
  Widget build(BuildContext context) {
    final color = switch (state) {
      BleLinkState.ready => Colors.green.shade600,
      BleLinkState.connecting || BleLinkState.discovering => Colors.orange,
      BleLinkState.failed => Colors.red,
      BleLinkState.idle => Colors.grey,
    };
    final label = switch (state) {
      BleLinkState.ready => '已连接',
      BleLinkState.connecting => '连接中',
      BleLinkState.discovering => '发现服务',
      BleLinkState.failed => '失败',
      BleLinkState.idle => '未连接',
    };
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: Theme.of(context)
              .textTheme
              .labelSmall
              ?.copyWith(color: color, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

/// 扫描结果里的一台设备。
class _CandidateTile extends StatelessWidget {
  const _CandidateTile({
    required this.candidate,
    required this.accent,
    required this.onConnect,
  });

  final ScanCandidate candidate;
  final Color accent;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final strong = candidate.rssi >= -60;
    final weak = candidate.rssi <= -78;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Row(
        children: [
          Icon(
            weak ? Icons.signal_cellular_alt_1_bar : Icons.signal_cellular_alt,
            size: 16,
            color: weak ? cs.outline : accent,
          ),
          const SizedBox(width: 8),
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
                    color: strong ? Colors.green.shade700 : cs.outline,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: onConnect,
            child: const Text('连接'),
          ),
        ],
      ),
    );
  }
}
