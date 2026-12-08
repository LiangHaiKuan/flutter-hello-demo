import 'dart:async';

import 'package:flutter/foundation.dart';

/// 队列任务状态。
enum TaskStatus {
  /// 等待中（尚未轮到）
  pending,
  /// 扫描中
  scanning,
  /// 连接中
  connecting,
  /// 发现服务中
  discovering,
  /// 查询设备信息 / 版本号中（0x93 指令）
  queryingVersion,
  /// OTA 传输中
  upgrading,
  /// OTA 传输完成，等待设备自动重启（约 15 秒）
  waitingReboot,
  /// 设备已重启，回连并下发马达震动指令做最终确认
  verifying,
  /// 成功
  success,
  /// 失败
  failed,
  /// 用户手动跳过/取消
  skipped,
  /// 黑名单/白名单拦截（未开始就被规则挡下，不进入升级流程）
  blocked,
}

/// 队列中单台设备的任务模型（可观察）。
///
/// 继承 [ChangeNotifier] 以便 UI 细粒度监听单行变化；同时队列控制器也会统一
/// 通知整体刷新。
class QueueTask extends ChangeNotifier {
  QueueTask(
    this.sn, {
    this.matchByName = false,
    this.mac,
    this.keepConnection = false,
    this.recordId,
  });

  /// 目标标识：默认为设备 SN；[matchByName] 为 true 时为蓝牙设备名称
  /// （特殊设备如 WeCom Note，按名称扫描匹配）。
  final String sn;
  final bool matchByName;

  /// 目标 MAC（特殊设备 / 通用系列批量模式）：预扫描已定位的设备地址，
  /// 非空时升级直接按 MAC 连接（跳过扫描），[sn] 仅用于显示名称。
  final String? mac;

  /// 写数据记录时用的标识（通用系列用 MAC，因为界面上的名字可能重复）。
  /// 为空时用 [sn]。
  final String? recordId;

  /// 升级完成后是否保留连接不主动断开（特殊设备：OTA 过程连接不可断）。
  /// 连接生命周期完全由设备控制（OTA 完成后设备自行断开），App 不做兜底断开。
  final bool keepConnection;

  TaskStatus _status = TaskStatus.pending;
  double _progress = 0; // 0~1，仅 upgrading 阶段有意义
  String? _errorMessage;
  int? _durationMs;

  // ---- 单台整体超时倒计时（仅用于 UI 展示，实际超时判定在 OtaRunner）----
  Timer? _clockTimer;
  DateTime? _deadline;

  /// 启动倒计时：每秒 notify 一次，驱动任务行刷新剩余时间。
  void startOverallClock(Duration timeout) {
    stopOverallClock();
    _deadline = DateTime.now().add(timeout);
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      notifyListeners();
      if (remainingMs == 0) stopOverallClock();
    });
  }

  /// 停止倒计时（任务终结/释放时调用）。
  void stopOverallClock() {
    _clockTimer?.cancel();
    _clockTimer = null;
    _deadline = null;
  }

  /// 剩余毫秒；未启动倒计时返回 null；已到点返回 0。
  int? get remainingMs {
    final d = _deadline;
    if (d == null) return null;
    final ms = d.difference(DateTime.now()).inMilliseconds;
    return ms < 0 ? 0 : ms;
  }

  TaskStatus get status => _status;
  double get progress => _progress;
  String? get errorMessage => _errorMessage;
  int? get durationMs => _durationMs;

  /// 是否处于任意"进行中"状态。
  bool get isRunning =>
      status == TaskStatus.scanning ||
      status == TaskStatus.connecting ||
      status == TaskStatus.discovering ||
      status == TaskStatus.queryingVersion ||
      status == TaskStatus.upgrading ||
      status == TaskStatus.waitingReboot ||
      status == TaskStatus.verifying;

  /// 是否已终结（成功/失败/跳过/拦截）。
  bool get isFinished =>
      status == TaskStatus.success ||
      status == TaskStatus.failed ||
      status == TaskStatus.skipped ||
      status == TaskStatus.blocked;

  void update({
    TaskStatus? status,
    double? progress,
    String? errorMessage,
    int? durationMs,
  }) {
    bool changed = false;
    if (status != null && status != _status) {
      _status = status;
      if (isFinished) stopOverallClock(); // 终态停止倒计时
      changed = true;
    }
    if (progress != null && (progress - _progress).abs() > 0.0001) {
      _progress = progress;
      changed = true;
    }
    if (errorMessage != null) {
      _errorMessage = errorMessage;
      changed = true;
    }
    if (durationMs != null) {
      _durationMs = durationMs;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// 跳过：仅在 pending 时允许。
  void markSkipped() {
    if (_status == TaskStatus.pending) {
      _status = TaskStatus.skipped;
      stopOverallClock();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    stopOverallClock();
    super.dispose();
  }
}
