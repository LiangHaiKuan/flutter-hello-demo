import 'package:flutter/foundation.dart';

/// 一台设备的下发任务状态。
enum SendTaskStatus {
  /// 等待中（尚未轮到）
  pending,

  /// 扫描设备中
  scanning,

  /// 连接中
  connecting,

  /// 发现服务中
  discovering,

  /// 订阅通知特征中
  notifying,

  /// 正在逐条下发指令
  sending,

  /// 全部指令通过
  success,

  /// 失败
  failed,

  /// 用户手动停止 / 跳过的
  skipped,

  /// 黑白名单拦截（未开始就被拦下）
  blocked,
}

/// 队列中单台设备的任务模型（可观察）。
class SendTask extends ChangeNotifier {
  SendTask(
    this.target, {
    required this.recordId,
    this.mac = '',
  });

  /// 连接目标（界面主标题）：SN / 蓝牙名 / MAC。
  final String target;

  /// 写数据记录时用的标识（T11 用完整 SM 码，通用系列用 MAC）。
  final String recordId;

  /// 运行后填上的实际 MAC（界面副标题显示）。
  String mac;

  SendTaskStatus _status = SendTaskStatus.pending;
  int _sent = 0;
  int _total = 0;
  String? _errorMessage;
  int? _durationMs;
  List<String> _replies = const [];

  SendTaskStatus get status => _status;
  int get sent => _sent;
  int get total => _total;
  String? get errorMessage => _errorMessage;
  int? get durationMs => _durationMs;
  List<String> get replies => _replies;

  /// 0~1 进度（按已下发条数算）。
  double get progress {
    if (_total <= 0) return 0;
    final v = _sent / _total;
    if (v <= 0) return 0;
    if (v >= 1) return 1;
    return v;
  }

  bool get isRunning =>
      _status == SendTaskStatus.scanning ||
      _status == SendTaskStatus.connecting ||
      _status == SendTaskStatus.discovering ||
      _status == SendTaskStatus.notifying ||
      _status == SendTaskStatus.sending;

  bool get isFinished =>
      _status == SendTaskStatus.success ||
      _status == SendTaskStatus.failed ||
      _status == SendTaskStatus.skipped ||
      _status == SendTaskStatus.blocked;

  void update({
    SendTaskStatus? status,
    int? sent,
    int? total,
    String? errorMessage,
    int? durationMs,
    String? mac,
    List<String>? replies,
  }) {
    var changed = false;
    if (status != null && status != _status) {
      _status = status;
      changed = true;
    }
    if (sent != null && sent != _sent) {
      _sent = sent;
      changed = true;
    }
    if (total != null && total != _total) {
      _total = total;
      changed = true;
    }
    if (errorMessage != null && errorMessage != _errorMessage) {
      _errorMessage = errorMessage;
      changed = true;
    }
    if (durationMs != null && durationMs != _durationMs) {
      _durationMs = durationMs;
      changed = true;
    }
    if (mac != null && mac != this.mac) {
      this.mac = mac;
      changed = true;
    }
    if (replies != null) {
      _replies = replies;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// 跳过：仅在 pending 时允许。
  void markSkipped() {
    if (_status == SendTaskStatus.pending) {
      _status = SendTaskStatus.skipped;
      notifyListeners();
    }
  }

  /// 拦截：仅在 pending 时允许。
  void markBlocked(String reason) {
    if (_status == SendTaskStatus.pending) {
      _status = SendTaskStatus.blocked;
      _errorMessage = reason;
      notifyListeners();
    }
  }
}
