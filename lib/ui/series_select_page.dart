import 'package:flutter/material.dart';

import '../config/app_meta.dart';
import '../series/product_series.dart';
import 'batch_send_page.dart';

/// ═════════════════════════════════════════════════════════════════
/// 系列选择页（App 打开的第一个界面）。
///
/// - 用户先选本次要下发的产品系列；
/// - **所有系列都能点进去**：连接策略还没适配的（R4-5 / T15）
///   进去后界面照常可用，只是不能开始下发；
/// - **选完不能返回重选**：选错系列只能把 App 彻底关掉重新打开
///   （pushReplacement 进入，路由栈里没有返回目标）。
/// ═════════════════════════════════════════════════════════════════
class SeriesSelectPage extends StatelessWidget {
  const SeriesSelectPage({super.key});

  void _pick(BuildContext context, ProductSeries series) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => BatchSendPage(series: series)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
            children: [
              Icon(Icons.bluetooth, size: 44, color: cs.primary),
              const SizedBox(height: 12),
              Text('选择产品系列',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text('不同系列的连接方式不同（怎么找到并认出设备），请先选本次要下发的系列',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: cs.outline)),
              const SizedBox(height: 24),
              for (final series in kProductSeriesList) ...[
                _SeriesCard(
                  series: series,
                  onTap: () => _pick(context, series),
                ),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.info_outline, size: 14, color: cs.outline),
                  const SizedBox(width: 4),
                  Text(
                    '选错系列？把 App 彻底关掉重新打开即可重选',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.outline),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // ---- 版本号 + 更新内容（拉到最后看）----
              const _VersionCard(),
            ],
          ),
        ),
      ),
    );
  }
}

/// 版本号 + 各版本更新内容。
class _VersionCard extends StatelessWidget {
  const _VersionCard();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, size: 16, color: cs.outline),
              const SizedBox(width: 6),
              Text(
                '当前版本 v$kAppVersionName（build $kAppVersionCode）',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final rel in kAppReleases) ...[
            Text(
              rel.versionLine +
                  (rel.version == kAppVersionName ? ' · 当前' : ''),
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: rel.version == kAppVersionName
                    ? cs.primary
                    : cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            for (final item in rel.items)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('· ',
                        style: TextStyle(fontSize: 12, color: cs.outline)),
                    Expanded(
                      child: Text(
                        item,
                        style: theme.textTheme.bodySmall?.copyWith(
                          height: 1.4,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (rel != kAppReleases.last) const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}

class _SeriesCard extends StatelessWidget {
  const _SeriesCard({required this.series, required this.onTap});

  final ProductSeries series;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final available = series.available;
    final accent = available ? cs.primary : Colors.orange.shade800;
    final icon = series.useScanList
        ? Icons.bluetooth_searching
        : switch (series.connectMode) {
            SeriesConnectMode.snBroadcast => Icons.bluetooth_audio,
            SeriesConnectMode.bleNamePrefix => Icons.sort_by_alpha,
            SeriesConnectMode.bleNameExact => Icons.badge_outlined,
            SeriesConnectMode.macExact => Icons.router_outlined,
          };

    return Card(
      elevation: 0,
      color: available ? null : cs.surfaceContainerHighest.withValues(alpha: 0.4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: available
              ? cs.primary.withValues(alpha: 0.45)
              : Colors.orange.withValues(alpha: 0.5),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(available ? icon : Icons.construction, size: 26, color: accent),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(series.displayName,
                            style: theme.textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: available
                                ? cs.primaryContainer
                                : Colors.orange.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            series.statusLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: available
                                  ? cs.onPrimaryContainer
                                  : Colors.orange.shade900,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(series.description,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.outline)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: accent),
            ],
          ),
        ),
      ),
    );
  }
}
