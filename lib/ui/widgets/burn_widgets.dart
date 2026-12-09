import 'package:flutter/material.dart';

/// 烧录页里的白卡片（带一圈细边）。
class BurnCard extends StatelessWidget {
  const BurnCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: child,
    );
  }
}

/// 卡片标题：序号徽章 + 标题（第 1 部分 / 第 2 部分 …）。
class BurnCardTitle extends StatelessWidget {
  const BurnCardTitle({
    super.key,
    required this.index,
    required this.title,
    required this.accent,
  });

  final int index;
  final String title;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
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
            style: theme.textTheme.labelSmall
                ?.copyWith(color: accent, fontWeight: FontWeight.w700),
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
      ],
    );
  }
}

/// 「已连接 xxx」/「未连接」状态条。
class DeviceBar extends StatelessWidget {
  const DeviceBar({
    super.key,
    required this.deviceName,
    required this.connected,
  });

  final String deviceName;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: connected
            ? Colors.green.withValues(alpha: 0.08)
            : cs.errorContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            connected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
            size: 17,
            color: connected ? Colors.green.shade700 : cs.error,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              connected ? '已连接：$deviceName' : '未连接设备，请返回重新连接',
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: connected ? null : cs.error,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
