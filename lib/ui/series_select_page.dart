import 'package:flutter/material.dart';

import '../series/series_profile.dart';
import '../series/series_registry.dart';
import 'series_workbench_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 一楼大厅：选系列。
///
/// 每个系列 = 一栋楼里的一个房间；房间里的装修各不相同，
/// 但楼体（扫码输入 + 蓝牙连接）是同一个，所以进哪个房间流程都一样。
///
/// 选完用 pushReplacement 进去，返回键直接回系统（不回到选择页），
/// 避免现场「点了返回还在半步空转」的迷惑状态。
/// ═══════════════════════════════════════════════════════════════════
class SeriesSelectPage extends StatelessWidget {
  const SeriesSelectPage({super.key});

  void _enter(BuildContext context, SeriesProfile series) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => SeriesWorkbenchPage(profile: series)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 28, 18, 24),
          children: [
            Icon(Icons.layers, size: 40, color: cs.primary),
            const SizedBox(height: 10),
            Text(
              '选择产品系列',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              '各系列广播包不同，先选系列再干活。\n扫码输入与蓝牙连接是所有系列共用的底座',
              textAlign: TextAlign.center,
              style:
                  theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
            const SizedBox(height: 22),
            for (final series in kSeriesList) ...[
              _SeriesCard(
                series: series,
                onTap: () => _enter(context, series),
              ),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.info_outline, size: 14, color: cs.outline),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '选错系列？把 App 彻底关掉重新打开即可重选',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.outline),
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

class _SeriesCard extends StatelessWidget {
  const _SeriesCard({required this.series, required this.onTap});

  final SeriesProfile series;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = series.accent;

    return Material(
      color: cs.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(series.icon, size: 24, color: accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            series.displayName,
                            style: theme.textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Text(
                            series.tag,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      series.description,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: cs.outline),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: accent.withValues(alpha: 0.7)),
            ],
          ),
        ),
      ),
    );
  }
}
