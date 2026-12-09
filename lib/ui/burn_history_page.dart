import 'package:flutter/material.dart';

import '../burn/burn_history.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 历史烧录数据。
///
/// 每烧成功一个码就记一条；删掉某条 → 这个码在表格里恢复成「可烧」。
/// 和旧 App 一样支持单条删除，另加「清空全部」方便换批次。
/// ═══════════════════════════════════════════════════════════════════
class BurnHistoryPage extends StatefulWidget {
  const BurnHistoryPage({super.key});

  @override
  State<BurnHistoryPage> createState() => _BurnHistoryPageState();
}

class _BurnHistoryPageState extends State<BurnHistoryPage> {
  Future<void> _delete(BurnRecord record) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这条记录'),
        content: Text('${record.code}\n\n删掉之后这个码可以重新烧录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) await BurnHistory.instance.remove(record.key);
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空本系列的记录'),
        content: const Text('只清当前这个系列的记录，另一个系列不受影响。\n'
            '清完这些码都会恢复成「可烧」，确定清空？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) await BurnHistory.instance.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final history = BurnHistory.instance;

    return Scaffold(
      appBar: AppBar(
        title: const Text('烧录数据'),
        backgroundColor: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            tooltip: '清空本系列记录',
            onPressed:
                history.seriesRecords.isEmpty ? null : _clearAll,
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: cs.outlineVariant),
        ),
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: history,
          builder: (context, _) {
            // 只显示当前系列的记录（两个系列各记各的，不交集）
            final list = history.seriesRecords;
            if (list.isEmpty) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.inbox_outlined,
                        size: 44, color: cs.outlineVariant),
                    const SizedBox(height: 10),
                    Text('还没有烧录记录',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: cs.outline)),
                  ],
                ),
              );
            }
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Row(
                    children: [
                      Text(
                        '共 ${list.length} 条',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.outline),
                      ),
                      const Spacer(),
                      Text(
                        '删掉记录 = 这个码可以重烧',
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: cs.outline),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 20),
                    itemCount: list.length,
                    separatorBuilder: (_, __) => Divider(
                      height: 1,
                      color: cs.outlineVariant.withValues(alpha: 0.6),
                    ),
                    itemBuilder: (context, index) {
                      final r = list[index];
                      return ListTile(
                        dense: true,
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        leading: Icon(Icons.check_circle,
                            size: 18, color: Colors.green.shade600),
                        title: Text(
                          r.code,
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 13.5),
                        ),
                        subtitle: Text(
                          '${r.mode} · ${r.time}',
                          style: theme.textTheme.labelSmall
                              ?.copyWith(color: cs.outline),
                        ),
                        trailing: IconButton(
                          tooltip: '删除',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => _delete(r),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
