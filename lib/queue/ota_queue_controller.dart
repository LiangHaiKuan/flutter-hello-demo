import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ble/ota_runner.dart';
import '../series/product_series.dart';
import 'queue_task.dart';

/// 队列整体的运行状态。
enum QueueRunState { idle, running, paused, stopped, completed }

/// 串行批量 OTA 队列控制器。
///
/// 职责：
/// - 接收一组 SN + 一份固件，**严格串行**地对每台设备执行完整 OTA；
/// - 单台失败不阻断队列，记录错误后自动进入下一台；
/// - 通过 [ValueListenable] 暴露任务列表与整体状态，供 UI 实时刷新；
/// - 支持中途停止：当前台完成后不再继续（不打断进行中的写入，避免设备变砖）。
class OtaQueueController extends ChangeNotifier {
  OtaQueueController();

  final List<QueueTask> _tasks = [];
  List<QueueTask> get tasks => List.unmodifiable(_tasks);

  QueueRunState _runState = QueueRunState.idle;
  QueueRunState get runState => _runState;

  ByteData? _firmware;
  bool _stopRequested = false;
  OtaRunner? _currentRunner;

  /// 单台设备结束回调（成功/失败都会调用一次，用于写入产线数据记录）。
  /// 由 UI 层注入，控制器本身不关心记录存储细节。
  Future<void> Function(QueueTask task, OtaResult result)? onDeviceFinished;

  /// 单台结束播报回调（UI 层注入，通常接到语音播报）。
  /// [isLast] 为 true 表示这是本次队列的**最后一台**（后面没有待跑设备），
  /// 调用方应在播完「成功/失败」后再播「全部OTA结束」。
  void Function(bool success, bool isLast)? onDeviceDone;

  /// 是否做「升级前后版本对比」（由首页「升级配置」注入，启动前设置）。
  bool compareVersion = true;

  /// 纯测试模式（由首页「升级配置」注入，启动前设置）。
  /// true = 只确认 bin 完整下发，不等重启/不回连/不比对/不发震动。
  bool testMode = false;

  /// 马达震动指令协议（由首页按所选系列注入，启动前设置）。
  MotorFeedbackMode motorFeedback = MotorFeedbackMode.legacyEcho;

  /// 版本查询指令（由首页「升级配置」注入，启动前设置）。
  /// true = 0x93 错位指令（内容多）；false = FF 55 AA 00 17（只回版本号）。
  bool useInfo93 = true;

  // 增量汇总计数：任务终结时增减，避免 UI 每帧遍历整个任务列表。
  int _successCount = 0;
  int _failedCount = 0;

  // 升级进度刷新节流：BLE 每个数据包回调一次 onProgress，这里把 UI 刷新压到约 10fps。
  static const Duration _progressThrottle = Duration(milliseconds: 100);
  // 固定纪元，用于计算单调的时间差（DateTime.now() 本身不参与运算）。
  final DateTime _epoch = DateTime.fromMillisecondsSinceEpoch(0);

  // 台间收敛窗口：成功/失败后都给 BLE 栈恢复时间，再开始下一台。
  // 失败往往伴随 BLE 栈异常，需要更长的恢复窗口，避免“上一台异常”污染“下一台扫描”。
  static const Duration _successGapBetweenDevices =
      Duration(milliseconds: 1200);
  static const Duration _failGapBetweenDevices = Duration(milliseconds: 3000);

  /// 汇总信息。
  int get successCount => _successCount;
  int get failedCount => _failedCount;

  /// 被黑/白名单拦截的台数（未进入升级流程）。
  int get blockedCount =>
      _tasks.where((t) => t.status == TaskStatus.blocked).length;

  /// 【黑白名单】把指定 SM 码标记为「已拦截」。
  /// [reasons]：sn → 拦截原因（黑名单拦截 / 不在白名单）。
  /// 被拦的台不占用 worker、不触发扫描、不写数据表。
  void markBlocked(Map<String, String> reasons) {
    if (_runState == QueueRunState.running) return;
    var any = false;
    for (final t in _tasks) {
      final reason = reasons[t.sn.trim()] ?? reasons[t.sn];
      if (reason == null) continue;
      if (t.status == TaskStatus.pending) {
        t.update(status: TaskStatus.blocked, errorMessage: reason);
        any = true;
      }
    }
    if (any) notifyListeners();
  }
  int get totalCount => _tasks.length;

  /// 重置任务列表（仅 idle/stopped/completed 时允许）。
  ///
  /// [matchByName] 为 true 时，[sns] 中的条目按蓝牙设备名称匹配
  /// （特殊设备入口）；默认按 SN 匹配。
  void setTargets(List<String> sns, {bool matchByName = false}) {
    if (_runState == QueueRunState.running) return;
    for (final t in _tasks) {
      t.dispose();
    }
    _tasks
      ..clear()
      ..addAll(sns.map((s) => QueueTask(s, matchByName: matchByName)));
    _successCount = 0;
    _failedCount = 0;
    _runState = QueueRunState.idle;
    notifyListeners();
  }

  /// 名称前缀匹配系列（T11）入队：
  /// - 连接目标 = 蓝牙名称（InnAIO-尾号），按名称匹配；
  /// - 数据记录 / 黑白名单展示用完整 SM 码（前缀+尾号）。
  void setNamePrefixTargets(List<({String bleName, String smCode})> devices) {
    if (_runState == QueueRunState.running) return;
    for (final t in _tasks) {
      t.dispose();
    }
    _tasks
      ..clear()
      ..addAll(devices.map((d) => QueueTask(
            d.bleName,
            matchByName: true,
            recordId: d.smCode,
          )));
    _successCount = 0;
    _failedCount = 0;
    _runState = QueueRunState.idle;
    notifyListeners();
  }

  /// 特殊设备批量入队：每台已由预扫描定位（名称 + MAC），
  /// 升级时按 MAC 直连（跳过扫描），列表按名称 + MAC 展示。
  /// 特殊设备 OTA 过程连接不可断：升级完成后不主动断开（连接由设备控制，
  /// OTA 完成后设备自行断开）。
  void setNameDeviceTargets(List<({String name, String mac})> devices) {
    if (_runState == QueueRunState.running) return;
    for (final t in _tasks) {
      t.dispose();
    }
    _tasks
      ..clear()
      ..addAll(devices.map((d) =>
          QueueTask(d.name, mac: d.mac, keepConnection: true)));
    _successCount = 0;
    _failedCount = 0;
    _runState = QueueRunState.idle;
    notifyListeners();
  }

  /// 通用系列批量入队：设备由扫描列表勾选得到（名称 + MAC），
  /// 升级时按 MAC 直连；记录里的第一列用 MAC。
  /// OTA 判定：bin 完整下发即成功（keepConnection，不等重启不回连）。
  void setMacDeviceTargets(List<({String name, String mac})> devices) {
    if (_runState == QueueRunState.running) return;
    for (final t in _tasks) {
      t.dispose();
    }
    _tasks
      ..clear()
      ..addAll(devices.map((d) => QueueTask(
            d.name.trim().isEmpty ? d.mac : '${d.name} (${d.mac})',
            mac: d.mac,
            keepConnection: true,
            recordId: d.mac,
          )));
    _successCount = 0;
    _failedCount = 0;
    _runState = QueueRunState.idle;
    notifyListeners();
  }

  /// 装载固件（运行期不可更换）。
  void setFirmware(ByteData data) {
    if (_runState == QueueRunState.running) return;
    _firmware = data;
    notifyListeners();
  }

  /// 启动队列。返回是否成功启动。
  Future<void> start() async {
    if (_runState == QueueRunState.running) return;
    if (_firmware == null) return;
    if (_tasks.isEmpty) return;

    _runState = QueueRunState.running;
    _stopRequested = false;
    notifyListeners();

    for (var i = 0; i < _tasks.length; i++) {
      if (_stopRequested) break;
      final task = _tasks[i];
      if (task.isFinished) continue; // 已被跳过的不重跑

      // 本轮是否为最后一台（后面没有待跑设备）——用于「全部OTA结束」播报
      final isLast = !_hasRunnableAfter(i);
      final result = await _runOne(task, isLastDevice: isLast);

      // 每台结束后：先确保上一台连接完全断开，再按成败停顿，
      // 给 BLE 栈足够的收敛窗口，避免残留连接/异常污染下一台扫描
      if (!_stopRequested && i < _tasks.length - 1) {
        await _currentRunner?.waitDisconnected();
        await Future<void>.delayed(result.success
            ? _successGapBetweenDevices
            : _failGapBetweenDevices);
      }
    }

    _runState = _stopRequested
        ? QueueRunState.stopped
        : QueueRunState.completed;
    _currentRunner = null;
    notifyListeners();
  }

  /// 队列中 [index] 之后是否还有会真正执行的设备（未结束 / 未被跳过）。
  /// 用于判断当前这台是不是「最后一台」。
  bool _hasRunnableAfter(int index) {
    for (var j = index + 1; j < _tasks.length; j++) {
      if (!_tasks[j].isFinished) return true;
    }
    return false;
  }

  /// 对单台设备执行完整 OTA 并更新任务状态，返回该台的最终结果。
  /// [isLastDevice] 为 true 表示这是本次队列的最后一台（用于结束播报）。
  Future<OtaResult> _runOne(QueueTask task, {required bool isLastDevice}) async {
    final runner = OtaRunner();
    _currentRunner = runner;

    // 进度回调节流：BLE 每个数据包都会回调一次（固件 MB 级，单台可触发上千次），
    // 若不节流，每包都会触发一次 UI 刷新，批量任务时造成明显卡顿。
    // 这里对 upgrading 进度做时间节流（约 10fps），阶段切换仍即时生效。
    var lastProgressNotify = Duration.zero;
    void onStage(OtaStage stage, double progress) {
      // idle/done 由结果回调统一更新任务终态，这里不碰 task，避免终态瞬间进度条闪回
      if (stage == OtaStage.idle || stage == OtaStage.done) return;
      final now = DateTime.now().difference(_epoch);
      if (stage == OtaStage.upgrading) {
        if (now - lastProgressNotify < _progressThrottle) return;
        task.update(status: TaskStatus.upgrading, progress: progress);
      } else {
        task.update(
          status: switch (stage) {
            OtaStage.scanning => TaskStatus.scanning,
            OtaStage.connecting => TaskStatus.connecting,
            OtaStage.queryingVersion => TaskStatus.queryingVersion,
            OtaStage.waitingReboot => TaskStatus.waitingReboot,
            OtaStage.verifying => TaskStatus.verifying,
            _ => TaskStatus.discovering,
          },
          progress: 0,
        );
      }
      lastProgressNotify = now;
      notifyListeners(); // 阶段切换 / 节流后的进度，供汇总栏与任务行监听
    }

    // 单台整体超时倒计时（仅 UI 展示；实际超时判定在 OtaRunner，口径一致）
    task.startOverallClock(OtaRunner.otaOverallTimeout);

    final result = await runner.runForSn(
      sn: task.sn,
      firmware: _firmware!,
      listener: onStage,
      matchByName: task.matchByName,
      mac: task.mac,
      keepConnection: task.keepConnection,
      compareVersion: compareVersion,
      testMode: testMode,
      motorFeedback: motorFeedback,
      useInfo93: useInfo93,
    );

    if (result.success) {
      task.update(
        status: TaskStatus.success,
        progress: 1,
        durationMs: result.durationMs,
      );
      _successCount++;
    } else {
      // 被 abort（停止）的归到 skipped，其它失败归 failed
      final skipped = _stopRequested;
      task.update(
        status: skipped ? TaskStatus.skipped : TaskStatus.failed,
        errorMessage: result.errorMessage,
        durationMs: result.durationMs,
      );
      if (!skipped) _failedCount++;
    }
    notifyListeners();

    // 产线数据记录：成功/失败都落一行（含失败的设备信息与版本号）。
    // 放在状态更新之后、下一台开始之前，确保记录顺序与产线实际顺序一致。
    final recorder = onDeviceFinished;
    if (recorder != null) {
      try {
        await recorder(task, result);
      } catch (e) {
        // 记录失败不影响队列继续
        debugPrint('[A4STAGE] ★ ⚠️ 写入数据记录失败: $e');
      }
    }

    // 语音播报：每台结束播「成功/失败」。
    // 不 await（播报在内部串行排队），不拖慢下一台开始；
    // 最后一台由 UI 在其后再排一条「全部OTA结束」。
    final announcer = onDeviceDone;
    if (announcer != null) {
      try {
        announcer(result.success, isLastDevice);
      } catch (e) {
        debugPrint('[A4STAGE] ★ ⚠️ 语音播报回调异常: $e');
      }
    }
    return result;
  }

  /// 请求停止队列：当前台会自然结束（或被 abort），之后不再继续。
  void requestStop() {
    if (_runState != QueueRunState.running) return;
    _stopRequested = true;
    // 中止当前进行中的那一台（仅置位标志/取消等待，不强制断开写入）
    _currentRunner?.abort();
    // 把尚未开始的全部标记为 skipped
    for (final t in _tasks) {
      if (t.status == TaskStatus.pending) t.markSkipped();
    }
    notifyListeners();
  }

  /// 清空（重置回初始态）。
  void reset() {
    if (_runState == QueueRunState.running) return;
    for (final t in _tasks) {
      t.dispose();
    }
    _tasks.clear();
    _successCount = 0;
    _failedCount = 0;
    _firmware = null;
    _runState = QueueRunState.idle;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final t in _tasks) {
      t.dispose();
    }
    _tasks.clear();
    super.dispose();
  }
}
