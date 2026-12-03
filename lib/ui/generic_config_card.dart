import 'package:flutter/material.dart';

import '../data/bt_param_store.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 通用系列的「① 升级配置」容器（对照参考工程 A4 的同名容器）。
///
/// 通用系列没有 SM 码，只能靠**扫描条件**圈定设备：
/// - 结果语音播报（每台结束播报成功/失败，全部结束播报「全部下发结束」）
/// - 蓝牙名称（包含匹配，留空 = 不过滤，附近所有设备都列出来）
/// - 信号强度下限（-100 ~ -20 dBm，默认 -60）
/// - 设备数量上限（勾选超过上限会提示）
///
/// 搜索按钮放在本容器里（开始 / 停止），扫描结果展示在「② 蓝牙列表」容器。
/// =============================================================
class GenericConfigCard extends StatelessWidget {
  const GenericConfigCard({
    super.key,
    required this.store,
    required this.nameCtl,
    required this.scanning,
    required this.foundCount,
    required this.selectedCount,
    required this.indexLabel,
    required this.onNameChanged,
    required this.onRssiChanged,
    required this.onStartScan,
    required this.onStopScan,
    required this.onAdjustMax,
  });

  final BtParamStore store;
  final TextEditingController nameCtl;
  final bool scanning;
  final int foundCount;
  final int selectedCount;
  final String indexLabel;
  final ValueChanged<String> onNameChanged;
  final ValueChanged<int> onRssiChanged;
  final VoidCallback onStartScan;
  final VoidCallback onStopScan;
  final VoidCallback onAdjustMax;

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
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.tune, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Text('$indexLabel 升级配置',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 10),

            // ---- 结果语音播报 ----
            _CheckRow(
              value: store.voiceEnabled,
              icon: Icons.volume_up_outlined,
              title: '结果语音播报',
              subtitle: store.voiceEnabled
                  ? '每台结束播报「成功/失败」，全部结束播报「全部下发结束」'
                  : '关闭语音提示（产线安静环境下使用）',
              onChanged: (v) => store.voiceEnabled = v,
            ),
            const SizedBox(height: 10),

            // ---- 蓝牙名称 ----
            TextField(
              controller: nameCtl,
              decoration: InputDecoration(
                isDense: true,
                labelText: '蓝牙名称',
                hintText: '留空 = 不过滤名称（附近设备全部列出）',
                prefixIcon: const Icon(Icons.bluetooth_searching, size: 20),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onChanged: onNameChanged,
            ),
            const SizedBox(height: 4),
            Text(
              '按名称「包含」匹配，忽略大小写；比如填 WeCom 会把 WeCom Note 也扫出来',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
            const SizedBox(height: 10),

            // ---- 信号强度下限 ----
            Row(
              children: [
                Icon(Icons.signal_cellular_alt, size: 16, color: cs.primary),
                const SizedBox(width: 6),
                Text('信号强度下限',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(fontWeight: FontWeight.w600)),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${store.genericMinRssi} dBm',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            Slider(
              value: store.genericMinRssi.toDouble().clamp(-100, -20).toDouble(),
              min: -100,
              max: -20,
              divisions: 16, // 每格 5 dBm
              label: '${store.genericMinRssi} dBm',
              onChanged: (v) => onRssiChanged(v.round()),
            ),
            Text(
              '数值越大越严格：-60 约 1~3 米，-80 更远；只显示达到下限的设备',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
            const SizedBox(height: 10),

            // ---- 搜索按钮 + 上限 ----
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: scanning ? null : onStartScan,
                  icon: const Icon(Icons.search, size: 18),
                  label: const Text('开始搜索'),
                ),
                FilledButton.tonalIcon(
                  onPressed: scanning ? onStopScan : null,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('停止搜索'),
                ),
                TextButton.icon(
                  onPressed: onAdjustMax,
                  icon: const Icon(Icons.lock_outline, size: 18),
                  label: Text('调整上限（${store.genericMaxCount} 台）'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              scanning
                  ? '正在搜索…已发现 $foundCount 台符合条件设备，已勾选 $selectedCount 台'
                  : '已发现 $foundCount 台符合条件设备，已勾选 $selectedCount / '
                      '上限 ${store.genericMaxCount} 台',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scanning ? cs.primary : cs.outline,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 复选框配置行（本卡片内部使用）。
class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.value,
    required this.title,
    required this.subtitle,
    required this.onChanged,
    this.icon,
  });

  final bool value;
  final String title;
  final String subtitle;
  final ValueChanged<bool> onChanged;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => onChanged(!value),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 34,
            height: 34,
            child: Checkbox(
              value: value,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (v) => onChanged(v ?? false),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (icon != null) ...[
                      Icon(icon!,
                          size: 16, color: value ? cs.primary : cs.outline),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: Text(
                        title,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: value ? cs.onSurface : cs.outline,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: cs.onSurfaceVariant, height: 1.35),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
