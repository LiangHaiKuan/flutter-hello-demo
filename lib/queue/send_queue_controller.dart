import 'package:flutter/foundation.dart';

import '../ble/device_sender.dart';
import '../data/command_plan.dart';
import '../series/product_series.dart';
import '../util/a4_log.dart';
import 'send_task.dart';

/// 队列整体的运行状态。
enum SendQueueRunState { idle, running, paused, stopped, completed }

/// 串行批量下发指令的队列控制器。
///
/// 职责：
/// - 接收一组目标（SN / 蓝牙名 / MAC）+ 一套蓝牙参数快照，
///   **严格串行**地对每台执行「连接 → 订阅 → 逐条下发 → 断开」；
/// - 单台失败不阻断队列，记录原因后自动进入下一台；
/// - 通过 [ChangeNotifier] 暴露任务列表与整体状态，供 UI 实时刷新；
/// - 支持中途停止：当前台尽快收尾，其余标记跳过。
class SendQueueController extends ChangeNotifier {
  final List<SendTask> _tasks = [];
  List<SendTask> get tasks => List.unmodifiable(_tasks);

  SendQueueRunState _runState = SendQueueRunState.idle;
  SendQueueRunState get runState => _runState;

  bool _stopRequested = false;
  DeviceSender? _current;

  // ---- 运行参数（开始前由页面注入快照，运行中改界面不影响本次）----
  SeriesConnectMode _mode = SeriesConnectMode.snBroadcast;
  String _serviceUuid = '';
  String _writeUuid = '';
  String _notifyUuid = '';
  String _smPrefix = '';
  List<SendCommand> _commands = const [];

  /// 单台结束回调（成功/失败都调一次，用于写数据记录）。
  Future<void> Function(SendTask task, SendResult result)? onDeviceFinished;

  /// 单台结束播报回调（[isLast] = 本次队列最后一台）。
  void Function(bool success, bool isLast)? onDeviceDone;

  int _successCount = 0;
  int _failedCount = 0;

  int get successCount => _successCount;
  int get failedCount => _failedCount;
  int get totalCount => _tasks.length;
  int get blockedCount =>
      _tasks.where((t) => t.status == SendTaskStatus.blocked).length;

  /// 本次运行的指令条数（汇总栏展示）。
  int get commandCount => _commands.length;

  /// 台间收敛窗口（给 BLE 栈恢复时间，避免上一台残留污染下一台）。
  static const Duration _successGap = Duration(milliseconds: 800);
  static const Duration _failGap = Duration(milliseconds: 2000);

  /// 配置本次队列：连接策略 + 蓝牙参数快照。
  void configure({
    required SeriesConnectMode mode,
    required String serviceUuid,
    required String writeUuid,
    required String notifyUuid,
    required List<SendCommand> commands,
    String smPrefix = '',
  }) {
    _mode = mode;
    _serviceUuid = serviceUuid;
    _writeUuid = writeUuid;
    _notifyUuid = notifyUuid;
    _smPrefix = smPrefix;
    _commands = commands.map((c) => c.clone()).toList(growable: false);
    notifyListeners();
  }

  /// 重置任务列表（仅 idle/stopped/completed 时允许）。
  void setTargets(List<({String target, String recordId})> targets) {
    if (_runState == SendQueueRunState.running) return;
    _tasks
      ..clear()
      ..addAll(targets.map((t) => SendTask(t.target, recordId: t.recordId)));
    _successCount = 0;
    _failedCount = 0;
    _runState = SendQueueRunState.idle;
    notifyListeners();
  }

  /// 把指定目标标记为「已拦截」（黑白名单）。
  /// [reasons]：recordId 或 target → 拦截原因。
  void markBlocked(Map<String, String> reasons) {
    if (_runState == SendQueueRunState.running) return;
    var any = false;
    for (final t in _tasks) {
      final reason = reasons[t.recordId] ?? reasons[t.target];
      if (reason == null) continue;
      if (t.status == SendTaskStatus.pending) {
        t.markBlocked(reason);
        any = true;
      }
    }
    if (any) notifyListeners();
  }

  /// 启动队列。
  Future<void> start() async {
    if (_runState == SendQueueRunState.running) return;
    if (_tasks.isEmpty) return;
    if (_commands.isEmpty) return;

    _runState = SendQueueRunState.running;
    _stopRequested = false;
    notifyListeners();

    for (var i = 0; i < _tasks.length; i++) {
      if (_stopRequested) break;
      final task = _tasks[i];
      if (task.isFinished) continue;

      final isLast = !_hasRunnableAfter(i);
      final result = await _runOne(task, isLastDevice: isLast);

      if (!_stopRequested && i < _tasks.length - 1) {
        await Future<void>.delayed(result.success ? _successGap : _failGap);
      }
    }

    _runState = _stopRequested
        ? SendQueueRunState.stopped
        : SendQueueRunState.completed;
    _current = null;
    notifyListeners();
  }

  bool _hasRunnableAfter(int index) {
    for (var j = index + 1; j < _tasks.length; j++) {
      if (!_tasks[j].isFinished) return true;
    }
    return false;
  }

  Future<SendResult> _runOne(SendTask task,
      {required bool isLastDevice}) async {
    final sender = DeviceSender();
    _current = sender;

    void onStage(SendStage stage, int sent, int total) {
      if (stage == SendStage.idle || stage == SendStage.done) return;
      task.update(
        status: switch (stage) {
          SendStage.scanning => SendTaskStatus.scanning,
          SendStage.connecting => SendTaskStatus.connecting,
          SendStage.discovering => SendTaskStatus.discovering,
          SendStage.notifying => SendTaskStatus.notifying,
          _ => SendTaskStatus.sending,
        },
        sent: sent,
        total: total,
      );
      notifyListeners();
    }

    final job = SendJob(
      target: task.target,
      recordId: task.recordId,
      mode: _mode,
      smPrefix: _smPrefix,
      serviceUuid: _serviceUuid,
      writeUuid: _writeUuid,
      notifyUuid: _notifyUuid,
      commands: _commands,
    );

    final result = await sender.run(job: job, listener: onStage);

    if (result.success) {
      task.update(
        status: SendTaskStatus.success,
        sent: result.sentCount,
        total: result.totalCount,
        durationMs: result.durationMs,
        mac: result.mac,
        replies: result.replies,
      );
      _successCount++;
    } else {
      final skipped = _stopRequested;
      task.update(
        status: skipped ? SendTaskStatus.skipped : SendTaskStatus.failed,
        sent: result.sentCount,
        total: result.totalCount,
        errorMessage: result.errorMessage,
        durationMs: result.durationMs,
        mac: result.mac,
        replies: result.replies,
      );
      if (!skipped) _failedCount++;
    }
    notifyListeners();

    final recorder = onDeviceFinished;
    if (recorder != null) {
      try {
        await recorder(task, result);
      } catch (e) {
        A4Log.stage('⚠️ 写入数据记录失败: $e');
      }
    }

    final announcer = onDeviceDone;
    if (announcer != null) {
      try {
        announcer(result.success, isLastDevice);
      } catch (e) {
        A4Log.stage('⚠️ 语音播报回调异常: $e');
      }
    }
    return result;
  }

  /// 请求停止队列：当前台尽快收尾，其余尚未开始的标记跳过。
  void requestStop() {
    if (_runState != SendQueueRunState.running) return;
    _stopRequested = true;
    _current?.abort();
    for (final t in _tasks) {
      if (t.status == SendTaskStatus.pending) t.markSkipped();
    }
    notifyListeners();
  }

  /// 清空（重置回初始态）。
  void reset() {
    if (_runState == SendQueueRunState.running) return;
    _tasks.clear();
    _successCount = 0;
    _failedCount = 0;
    _runState = SendQueueRunState.idle;
    notifyListeners();
  }
}
