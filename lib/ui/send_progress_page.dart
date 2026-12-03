import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../queue/send_queue_controller.dart';
import '../queue/send_task.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 排队下发指令页（以前是「排队 OTA」界面，现在换成下发指令的队列）
///
/// 逐台串行：连接 → 发现服务 → 订阅通知 → 逐条下发校验 → 断开 → 下一台。
/// 单台失败不中断队列；底部可停止（当前台自然收尾，其余跳过）。
/// ═══════════════════════════════════════════════════════════════════
class SendProgressPage extends StatefulWidget {
  const SendProgressPage({
    super.key,
    required this.queue,
    required this.seriesName,
  });

  final SendQueueController queue;
  final String seriesName;

  @override
  State<SendProgressPage> createState() => _SendProgressPageState();
}

class _SendProgressPageState extends State<SendProgressPage> {
  @override
  void initState() {
    super.initState();
    // 下发期间保持屏幕常亮，避免息屏导致蓝牙中断
    WakelockPlus.enable();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.queue.start();
    });
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('下发进度'),
        leading: AnimatedBuilder(
          animation: widget.queue,
          builder: (context, _) => IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: widget.queue.runState == SendQueueRunState.running
                ? null
                : () => Navigator.of(context).pop(),
          ),
        ),
      ),
      body: Column(
        children: [
          _SummaryBar(queue: widget.queue, seriesName: widget.seriesName),
          const Divider(height: 1),
          Expanded(
            child: widget.queue.tasks.isEmpty
                ? const Center(child: Text('队列为空'))
                : ListView.separated(
                    itemCount: widget.queue.tasks.length,
                    separatorBuilder: (context, index) =>
                        const Divider(height: 1, indent: 16, endIndent: 16),
                    itemBuilder: (_, i) =>
                        _TaskTile(task: widget.queue.tasks[i]),
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: AnimatedBuilder(
                animation: widget.queue,
                builder: (context, _) {
                  final running =
                      widget.queue.runState == SendQueueRunState.running;
                  return running
                      ? FilledButton.tonalIcon(
                          onPressed: _confirmStop,
                          icon: const Icon(Icons.stop_circle_outlined),
                          label: const Text('停止队列'),
                        )
                      : FilledButton.icon(
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.check),
                          label: const Text('完成'),
                        );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmStop() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('停止队列'),
        content: const Text('当前正在下发的设备会尽快收尾并断开，其余设备将被跳过。是否继续？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('停止'),
          ),
        ],
      ),
    );
    if (ok == true) widget.queue.requestStop();
  }
}

// -------------------- 顶部汇总 --------------------

class _SummaryBar extends StatelessWidget {
  const _SummaryBar({required this.queue, required this.seriesName});

  final SendQueueController queue;
  final String seriesName;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: queue,
      builder: (context, _) {
        final theme = Theme.of(context);
        final total = queue.totalCount;
        final done =
            queue.successCount + queue.failedCount + queue.blockedCount;
        final overall = total == 0 ? 0.0 : done / total;
        final stateText = switch (queue.runState) {
          SendQueueRunState.idle => '待启动',
          SendQueueRunState.running => '进行中',
          SendQueueRunState.paused => '已暂停',
          SendQueueRunState.stopped => '已停止',
          SendQueueRunState.completed => '已完成',
        };

        return Container(
          width: double.infinity,
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '$seriesName · ${queue.commandCount} 条指令/台',
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(stateText,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: overall),
              const SizedBox(height: 6),
              Row(
                children: [
                  _Badge('总数 $total', theme.colorScheme.outline),
                  const SizedBox(width: 8),
                  _Badge('成功 ${queue.successCount}', Colors.green),
                  const SizedBox(width: 8),
                  _Badge('失败 ${queue.failedCount}', theme.colorScheme.error),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text, this.color);
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(text, style: TextStyle(fontSize: 12, color: color)),
    );
  }
}

// -------------------- 单行任务 --------------------

class _TaskTile extends StatelessWidget {
  const _TaskTile({required this.task});
  final SendTask task;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: task,
      builder: (context, _) {
        return ListTile(
          leading: _statusIcon(task.status),
          title: Text(
            task.target,
            style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
          ),
          subtitle: _subtitle(task),
          trailing: _trailing(task),
        );
      },
    );
  }

  Widget _statusIcon(SendTaskStatus s) {
    return switch (s) {
      SendTaskStatus.pending =>
        const CircleAvatar(child: Icon(Icons.hourglass_empty, size: 18)),
      SendTaskStatus.scanning ||
      SendTaskStatus.connecting ||
      SendTaskStatus.discovering ||
      SendTaskStatus.notifying =>
        const SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
      SendTaskStatus.sending => const CircleAvatar(
          backgroundColor: Colors.blue,
          child: Icon(Icons.send, color: Colors.white, size: 18)),
      SendTaskStatus.success => const CircleAvatar(
          backgroundColor: Colors.green,
          child: Icon(Icons.check, color: Colors.white, size: 18)),
      SendTaskStatus.failed => const CircleAvatar(
          backgroundColor: Colors.red,
          child: Icon(Icons.close, color: Colors.white, size: 18)),
      SendTaskStatus.skipped => const CircleAvatar(
          backgroundColor: Colors.grey,
          child: Icon(Icons.skip_next, color: Colors.white, size: 18)),
      SendTaskStatus.blocked => const CircleAvatar(
          backgroundColor: Colors.deepOrange,
          child: Icon(Icons.block, color: Colors.white, size: 18)),
    };
  }

  Widget _subtitle(SendTask t) {
    if (t.isRunning) {
      final stageText = switch (t.status) {
        SendTaskStatus.scanning => '扫描设备中…',
        SendTaskStatus.connecting => '连接中…',
        SendTaskStatus.discovering => '发现服务中…',
        SendTaskStatus.notifying => '订阅通知特征中…',
        SendTaskStatus.sending => t.total <= 0
            ? '下发指令中…'
            : '下发第 ${(t.sent + 1).clamp(1, t.total)}/${t.total} 条…',
        _ => '',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(stageText),
          if (t.total > 0) ...[
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: t.progress),
            ),
          ],
        ],
      );
    }
    if (t.status == SendTaskStatus.success) {
      final sec =
          t.durationMs == null ? '' : ' · ${(t.durationMs! / 1000).toStringAsFixed(1)}s';
      return Text('成功（${t.sent}/${t.total} 条）$sec');
    }
    if (t.status == SendTaskStatus.failed) {
      return Text(
        t.errorMessage == null ? '失败' : '失败：${t.errorMessage}',
        style: const TextStyle(color: Colors.red),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    if (t.status == SendTaskStatus.skipped) {
      return const Text('已跳过', style: TextStyle(color: Colors.grey));
    }
    if (t.status == SendTaskStatus.blocked) {
      return Text(
        t.errorMessage == null ? '已拦截' : '🚫 ${t.errorMessage}',
        style: const TextStyle(color: Colors.deepOrange),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    return const Text('等待中…');
  }

  Widget? _trailing(SendTask t) {
    if (t.mac.isNotEmpty && t.mac != t.target) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(t.mac,
              style: const TextStyle(
                fontSize: 11,
                color: Colors.grey,
                fontFeatures: [FontFeature.tabularFigures()],
              )),
          if (t.isRunning && t.total > 0)
            Text('${t.sent}/${t.total}',
                style: const TextStyle(fontSize: 11, color: Colors.grey))
          else if (t.status == SendTaskStatus.pending)
            const Text('排队', style: TextStyle(color: Colors.grey, fontSize: 12)),
        ],
      );
    }
    if (t.isRunning && t.total > 0) {
      return Text('${t.sent}/${t.total}',
          style: const TextStyle(
            fontSize: 12,
            color: Colors.grey,
            fontFeatures: [FontFeature.tabularFigures()],
          ));
    }
    if (t.status == SendTaskStatus.pending) {
      return const Text('排队', style: TextStyle(color: Colors.grey, fontSize: 12));
    }
    return null;
  }
}
