import 'package:flutter/material.dart';

import '../ble/generic_scanner.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 通用系列的「② 蓝牙列表」容器（对照参考工程 A4 的同名容器）。
///
/// - 每台一行：勾选框 + 蓝牙名称 + MAC + 信号强度 + 「测试一下」；
/// - 按信号强弱排序，每 3 秒刷新一次；
/// - 「一键下发指令」把勾选的设备交给队列按 MAC 逐台连接下发。
/// =============================================================
class GenericDeviceListCard extends StatelessWidget {
  const GenericDeviceListCard({
    super.key,
    required this.devices,
    required this.selected,
    required this.testing,
    required this.maxCount,
    required this.canSend,
    required this.indexLabel,
    required this.onToggle,
    required this.onTest,
    required this.onSend,
  });

  final List<GenericDevice> devices;

  /// 已勾选（MAC → 快照，设备暂时消失也不丢选择）。
  final Map<String, GenericDevice> selected;
  final Set<String> testing;
  final int maxCount;
  final bool canSend;
  final String indexLabel;
  final void Function(GenericDevice device, bool checked) onToggle;
  final Future<void> Function(GenericDevice device) onTest;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bluetooth, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('$indexLabel 蓝牙列表（${devices.length} 台）',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
                FilledButton.icon(
                  onPressed: canSend ? onSend : null,
                  icon: const Icon(Icons.send, size: 18),
                  label: Text('一键下发（${selected.length} 台）'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '已勾选 ${selected.length} / 上限 $maxCount 台 · '
              '按信号强弱排序，每 3 秒刷新',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
            const SizedBox(height: 8),
            if (devices.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  '还没有搜到设备：填好蓝牙名称 / 信号下限后点「开始搜索」',
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
                ),
              ),
            for (final d in devices) ...[
              _DeviceRow(
                device: d,
                checked: selected.containsKey(d.mac),
                testing: testing.contains(d.mac),
                onToggle: (v) => onToggle(d, v),
                onTest: () => onTest(d),
              ),
              const SizedBox(height: 8),
            ],
            // 勾选了但暂时没扫到的设备（防止用户以为丢了）
            for (final d in selected.values
                .where((s) => !devices.any((x) => x.mac == s.mac))) ...[
              _DeviceRow(
                device: d,
                checked: true,
                testing: testing.contains(d.mac),
                dimmed: true,
                onToggle: (v) => onToggle(d, v),
                onTest: () => onTest(d),
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.device,
    required this.checked,
    required this.testing,
    required this.onToggle,
    required this.onTest,
    this.dimmed = false,
  });

  final GenericDevice device;
  final bool checked;
  final bool testing;
  final ValueChanged<bool> onToggle;
  final VoidCallback onTest;

  /// true = 已勾选但当前没扫到（显示淡一点）。
  final bool dimmed;

  Color _rssiColor() {
    if (device.rssi >= -60) return Colors.green.shade700;
    if (device.rssi >= -75) return Colors.orange.shade800;
    return Colors.red.shade700;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Opacity(
      opacity: dimmed ? 0.6 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: checked
              ? cs.primaryContainer.withValues(alpha: 0.35)
              : cs.surfaceContainerHighest.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color:
                checked ? cs.primary.withValues(alpha: 0.6) : cs.outlineVariant,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            Checkbox(
              value: checked,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (v) => onToggle(v ?? false),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    dimmed ? '${device.mac}（暂时没扫到）' : device.mac,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(fontFamily: 'monospace', color: cs.outline),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${device.rssi} dBm',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: _rssiColor(),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                SizedBox(
                  height: 26,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: testing ? null : onTest,
                    child: testing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('测试一下', style: TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
