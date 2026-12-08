import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../queue/ota_queue_controller.dart';
import '../queue/queue_task.dart';

class QueueProgressPage extends StatefulWidget {
  const QueueProgressPage({
    super.key,
    required this.queue,
    required this.firmwareName,
  });

  final OtaQueueController queue;
  final String firmwareName;

  @override
  State<QueueProgressPage> createState() => _QueueProgressPageState();
}

class _QueueProgressPageState extends State<QueueProgressPage> {
  @override
  void initState() {
    super.initState();
    // 升级期间保持屏幕常亮，避免息屏导致蓝牙中断
    WakelockPlus.enable();
    // 进入后立即启动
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
        title: const Text('升级进度'),
        leading: AnimatedBuilder(
          animation: widget.queue,
          builder: (context, _) => IconButton(
            icon: const Icon(Icons.arrow_back),
            // 运行中禁用返回，避免误触中断
            onPressed: widget.queue.runState == QueueRunState.running
                ? null
                : () => Navigator.of(context).pop(),
          ),
        ),
      ),
      body: Column(
        children: [
          // ---- 顶部汇总 ----
          _SummaryBar(queue: widget.queue, firmwareName: widget.firmwareName),
          const Divider(height: 1),

          // ---- 任务列表 ----
          Expanded(
            child: widget.queue.tasks.isEmpty
                ? const Center(child: Text('队列为空'))
                : ListView.separated(
                    itemCount: widget.queue.tasks.length,
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, indent: 16, endIndent: 16),
                    itemBuilder: (_, i) =>
                        _TaskTile(task: widget.queue.tasks[i]),
                  ),
          ),

          // ---- 底部操作 ----
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: AnimatedBuilder(
                animation: widget.queue,
                builder: (context, _) {
                  final running = widget.queue.runState == QueueRunState.running;
                  return running
                      ? FilledButton.tonalIcon(
                          onPressed: () => _confirmStop(),
                          icon: const Icon(Icons.stop_circle_outlined),
                          label: const Text('停止队列'),
                        )
                      : FilledButton.icon(
                          onPressed: _done,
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
        content: const Text('当前正在升级的设备会自然结束，其余设备将被跳过。是否继续？'),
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
    if (ok == true) {
      widget.queue.requestStop();
    }
  }

  void _done() {
    Navigator.of(context).pop();
  }
}

// -------------------- 顶部汇总 --------------------

class _SummaryBar extends StatelessWidget {
  const _SummaryBar({required this.queue, required this.firmwareName});
  final OtaQueueController queue;
  final String firmwareName;

  @override
  Widget build(BuildContext context) {
    // 只监听队列自身：阶段切换/节流后的进度变化时，仅重建本栏（不重排行列表）。
    return AnimatedBuilder(
      animation: queue,
      builder: (context, _) {
        final theme = Theme.of(context);
        final total = queue.totalCount;
        // 已终结 = 成功 + 失败 + 被拦截（拦截的台不会跑，但要计入整体进度，
        // 否则总数 10 拦 2 台时进度条永远到不了 100%）
        final done = queue.successCount +
            queue.failedCount +
            queue.blockedCount;
        final overall = total == 0 ? 0.0 : done / total;
        final stateText = switch (queue.runState) {
          QueueRunState.idle => '待启动',
          QueueRunState.running => '进行中',
          QueueRunState.paused => '已暂停',
          QueueRunState.stopped => '已停止',
          QueueRunState.completed => '已完成',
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
                    child: Text('固件：$firmwareName',
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall),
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
                  // 关闭版本对比时明确提示，避免误以为漏了校验
                  if (queue.testMode) ...[
                    const SizedBox(width: 8),
                    _Badge('纯测试模式', Colors.red),
                  ] else if (!queue.compareVersion) ...[
                    const SizedBox(width: 8),
                    _Badge('不比对版本', Colors.orange),
                  ],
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
  final QueueTask task;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: task,
      builder: (context, _) {
        return ListTile(
          leading: _statusIcon(task.status),
          title: Text(
            task.sn,
            style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
          ),
          subtitle: _subtitle(task),
          trailing: _trailing(task),
        );
      },
    );
  }

  Widget _statusIcon(TaskStatus s) {
    return switch (s) {
      TaskStatus.pending =>
        const CircleAvatar(child: Icon(Icons.hourglass_empty, size: 18)),
      TaskStatus.scanning ||
      TaskStatus.connecting ||
      TaskStatus.discovering ||
      TaskStatus.queryingVersion =>
        const SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
      TaskStatus.upgrading =>
        const CircleAvatar(
            backgroundColor: Colors.blue,
            child: Icon(Icons.upload, color: Colors.white, size: 18)),
      TaskStatus.waitingReboot =>
        const CircleAvatar(
            backgroundColor: Colors.orange,
            child: Icon(Icons.restart_alt, color: Colors.white, size: 18)),
      TaskStatus.verifying =>
        const CircleAvatar(
            backgroundColor: Colors.teal,
            child: Icon(Icons.verified_outlined, color: Colors.white, size: 18)),
      TaskStatus.success =>
        const CircleAvatar(
            backgroundColor: Colors.green,
            child: Icon(Icons.check, color: Colors.white, size: 18)),
      TaskStatus.failed =>
        const CircleAvatar(
            backgroundColor: Colors.red,
            child: Icon(Icons.close, color: Colors.white, size: 18)),
      TaskStatus.skipped =>
        const CircleAvatar(
            backgroundColor: Colors.grey,
            child: Icon(Icons.skip_next, color: Colors.white, size: 18)),
      TaskStatus.blocked =>
        const CircleAvatar(
            backgroundColor: Colors.deepOrange,
            child: Icon(Icons.block, color: Colors.white, size: 18)),
    };
  }

  Widget _subtitle(QueueTask t) {
    if (t.isRunning) {
      final stageText = switch (t.status) {
        TaskStatus.scanning => '扫描设备中…',
        TaskStatus.connecting => '连接中…',
        TaskStatus.discovering => '发现服务中…',
        TaskStatus.queryingVersion => '查询设备版本号…',
        TaskStatus.upgrading => '升级中 ${(t.progress * 100).toStringAsFixed(0)}%',
        TaskStatus.waitingReboot => '等待设备重启（约15秒）…',
        TaskStatus.verifying => '回连验证中（发震动指令）…',
        _ => '',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(stageText),
          if (t.status == TaskStatus.upgrading) ...[
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: t.progress),
            ),
          ],
        ],
      );
    }
    if (t.status == TaskStatus.success) {
      return Text(t.durationMs == null
          ? '成功'
          : '成功 · ${(t.durationMs! / 1000).toStringAsFixed(1)}s');
    }
    if (t.status == TaskStatus.failed) {
      return Text(
        t.errorMessage == null ? '失败' : '失败：${t.errorMessage}',
        style: const TextStyle(color: Colors.red),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    if (t.status == TaskStatus.skipped) {
      return const Text('已跳过',
          style: TextStyle(color: Colors.grey));
    }
    if (t.status == TaskStatus.blocked) {
      return Text(
        t.errorMessage == null ? '已拦截' : '🚫 ${t.errorMessage}',
        style: const TextStyle(color: Colors.deepOrange),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    return const Text('等待中…');
  }

  /// 剩余毫秒 → m:ss（向上取整，避免显示 0:00 后还剩零头）。
  String _formatRemaining(int ms) {
    final s = (ms / 1000).ceil();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  Widget? _trailing(QueueTask t) {
    // 进行中：显示单台整体超时（默认 5min）的剩余倒计时；<1min 橙色警示
    final ms = t.isRunning ? t.remainingMs : null;
    final remaining = ms == null ? null : _formatRemaining(ms);
    final remainColor = (ms ?? 0) < 60 * 1000 ? Colors.orange : Colors.grey;

    if (t.mac != null) {
      // 特殊设备批量：显示 MAC（同名设备靠 MAC 区分）+ 倒计时/排队
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(t.mac!,
              style: const TextStyle(
                fontSize: 11,
                color: Colors.grey,
                fontFeatures: [FontFeature.tabularFigures()],
              )),
          if (remaining != null)
            Text('剩余 $remaining',
                style: TextStyle(
                  fontSize: 11,
                  color: remainColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ))
          else if (t.status == TaskStatus.pending)
            const Text('排队', style: TextStyle(color: Colors.grey, fontSize: 12)),
        ],
      );
    }
    if (remaining != null) {
      return Text('剩余 $remaining',
          style: TextStyle(
            fontSize: 12,
            color: remainColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          ));
    }
    if (t.status == TaskStatus.pending) {
      return const Text('排队', style: TextStyle(color: Colors.grey, fontSize: 12));
    }
    return null;
  }
}
