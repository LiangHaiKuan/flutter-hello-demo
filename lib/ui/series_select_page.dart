import 'package:flutter/material.dart';

import '../series/product_series.dart';
import 'generic_home_page.dart';
import 'home_page.dart';
import 'r4_7_home_page.dart';

/// ═════════════════════════════════════════════════════════════════
/// 系列选择页（App 打开的第一个界面）。
///
/// - 用户主动选择本次要升级的产品系列；
/// - **所有系列都能点进去**：广播过滤还没适配的（R4-5 / T15）
///   进入后界面上第②个容器显示「占坑使用」，其它容器照常可用；
/// - **选完不能返回重选**：选错系列只能把 App 彻底关掉重新打开
///   （页面用 pushReplacement 进入，路由栈里没有返回目标）。
/// ═════════════════════════════════════════════════════════════════
class SeriesSelectPage extends StatelessWidget {
  const SeriesSelectPage({super.key});

  void _pick(BuildContext context, ProductSeries series) {
    // 每个系列进对应工作页（替换路由，不可返回重选）
    final Widget target = switch (series.workKind) {
      SeriesWorkKind.snBatch => HomePage(series: series),
      SeriesWorkKind.generic => GenericHomePage(series: series),
      SeriesWorkKind.specialR47 => R4_7HomePage(series: series),
    };
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => target),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return PopScope(
      // 选择页不允许返回（返回 = 退出 App，由系统处理）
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
              Text('不同系列的广播包不同，请先选择本次要升级的系列',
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
            ],
          ),
        ),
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
    final icon = switch (series.workKind) {
      SeriesWorkKind.generic => Icons.devices_other,
      SeriesWorkKind.specialR47 => Icons.electrical_services,
      SeriesWorkKind.snBatch =>
        available ? Icons.bluetooth_audio : Icons.construction,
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
              Icon(icon, size: 26, color: accent),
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
