import 'package:flutter/material.dart';

import '../config/app_meta.dart';
import '../series/series_profile.dart';
import '../series/series_registry.dart';
import 'burn_method_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 一楼大厅：选系列。
///
/// - 可用的系列（自营 / T11）点进去 = 三种烧录入口；
/// - 占坑系列照样列出来，点一下弹「暂未开发」，不进烧录流程；
/// - 选完用 pushReplacement，返回键直接退出 App（不回到半步空转）。
/// ═══════════════════════════════════════════════════════════════════
class SeriesSelectPage extends StatelessWidget {
  const SeriesSelectPage({super.key});

  Future<void> _enter(BuildContext context, SeriesProfile series) async {
    if (!series.available) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${series.displayName} · 待开发'),
          content: const Text(
            '这个系列还没有适配烧录流程。\n\n'
            '当前只有「自营系列」和「T11 系列」能烧，'
            '其余系列先把位置留在这里，等做了再开放。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    if (!context.mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => BurnMethodPage(profile: series)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 26, 18, 24),
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF2196F3), Color(0xFF0D47A1)],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Text(
                    'SN',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      height: 1.0,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '选择产品系列',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              '不同系列的烧录指令不一样，先选本次要烧的系列',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
            const SizedBox(height: 20),
            for (final series in kSeriesList) ...[
              _SeriesCard(
                series: series,
                onTap: () => _enter(context, series),
              ),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 10),
            const _VersionFooter(),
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
    final available = series.available;
    final accent = available ? series.accent : Colors.blueGrey.shade400;

    return Material(
      color: available
          ? cs.surface
          : cs.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: available
                  ? accent.withValues(alpha: 0.35)
                  : cs.outlineVariant,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: available ? 0.12 : 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  available ? series.icon : Icons.construction,
                  size: 23,
                  color: accent,
                ),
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
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: available ? null : cs.onSurfaceVariant,
                            ),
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
              Icon(
                available ? Icons.chevron_right : Icons.lock_clock,
                color: accent.withValues(alpha: 0.75),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部版本号（点一下看更新记录）。
class _VersionFooter extends StatelessWidget {
  const _VersionFooter();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Center(
      child: TextButton.icon(
        onPressed: () {
          showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('$kAppName v$kAppVersionName（build $kAppVersionCode）'),
              content: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final rel in kAppReleases) ...[
                      Text(
                        rel.versionLine,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final item in rel.items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text('· $item',
                              style: theme.textTheme.bodySmall),
                        ),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('关闭'),
                ),
              ],
            ),
          );
        },
        icon: const Icon(Icons.info_outline, size: 15),
        label: Text(
          'v$kAppVersionName · 更新记录',
          style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
        ),
      ),
    );
  }
}
