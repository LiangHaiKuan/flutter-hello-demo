import 'dart:convert';

class DeviceInfo {
  final String sn;
  final int deviceId;
  final String deviceNo;
  final int tenantId;
  final Map<String, dynamic> heartbeat;
  final Map<String, dynamic> rawPayload;

  /// 完整心跳报文（dataType=002）的服务器时间，0 表示最近一段心跳里没有 002。
  ///
  /// 设备有两种心跳：`dataType=001` 只有 SN/电量/存储等 7 个字段；
  /// `dataType=002` 才是全量报文（4g_rssi、IMEI、ICCID、固件、录音状态…）。
  /// 002 的间隔实测 39~211 秒，所以"最近 20 条心跳"里几乎必然包含几条。
  final int fullHeartbeatAtMs;

  /// 设备台账（`/iot/my-device/page`）里的一条记录。
  ///
  /// 2026-12 平台升级后新增的接口，比心跳表更完整也更稳定：
  /// 固件版本、电量、充电状态、存储、`lastStatusJson`（含 4g_rssi/recordStatus）
  /// 都在这里，不用再翻心跳 rawPayload 找 dataType=002 那一行。
  final Map<String, dynamic> ledger;

  const DeviceInfo({
    required this.sn,
    required this.deviceId,
    required this.deviceNo,
    required this.tenantId,
    required this.heartbeat,
    required this.rawPayload,
    this.fullHeartbeatAtMs = 0,
    this.ledger = const {},
  });

  /// 是否拿到了完整报文（含 4G 信号）。
  bool get hasFullHeartbeat => fullHeartbeatAtMs > 0;

  /// 完整报文距今多少分钟，-1 表示没有拿到完整报文。
  int get fullHeartbeatAgeMinutes {
    final ts = fullHeartbeatAtMs;
    if (ts <= 0) return -1;
    final diff = DateTime.now().millisecondsSinceEpoch - ts;
    return diff <= 0 ? 0 : (diff ~/ 60000);
  }

  /// 完整报文距今多少秒，判断 5 分钟线更精确。
  int get fullHeartbeatAgeSeconds {
    final ts = fullHeartbeatAtMs;
    if (ts <= 0) return -1;
    final diff = DateTime.now().millisecondsSinceEpoch - ts;
    return diff <= 0 ? 0 : diff ~/ 1000;
  }

  /// 4G 信号档位（0~31，31 最强）。4g_rssi 已是模组换算好的等级值，
  /// 没有正负号，直接用，不要再取负。
  String get signalLabel => hasSignal ? '$rssi/31' : '无';

  String get imei => rawPayload['4g_imei']?.toString() ?? '';
  String get iccid => rawPayload['4g_iccid']?.toString() ?? '';
  String get modemVersion => rawPayload['4g_version']?.toString() ?? '';
  int get remainPower => (rawPayload['remainPower'] as num?)?.toInt() ?? -1;
  int get recordStatus => (rawPayload['recordStatus'] as num?)?.toInt() ?? -1;

  bool get online {
    final fromHeartbeat = heartbeat['onlineStatus'];
    if (fromHeartbeat != null) return fromHeartbeat == 1;
    // 心跳表还没记录（新机刚注册）时退回台账；台账的 onlineStatus 会滞后，
    // 真正的在线判定靠下面的心跳新鲜度。
    return ledger['onlineStatus'] == 1;
  }

  /// 最新一条心跳的毫秒时间戳（服务器时间）。心跳表为空时退回台账的 lastHeartbeatTime。
  int get heartbeatAtMs {
    final ts = (heartbeat['createTime'] as num?)?.toInt() ?? 0;
    if (ts > 0) return ts;
    final text = ledger['lastHeartbeatTime']?.toString() ?? '';
    final parsed = DateTime.tryParse(text);
    return parsed?.millisecondsSinceEpoch ?? 0;
  }

  /// 心跳距今多少分钟。设备每隔一段时间上报一次，
  /// 超时未上报说明设备已经掉线（比 onlineStatus 字段可靠得多——
  /// 实测过 67 分钟前的心跳 onlineStatus 依然是 1，台账里的 onlineStatus
  /// 同一台机器一天前的心跳也还是 1）。
  int get heartbeatAgeMinutes {
    final ts = heartbeatAtMs;
    if (ts <= 0) return -1;
    final diff = DateTime.now().millisecondsSinceEpoch - ts;
    // 服务器与手机可能有秒级偏差，这里容忍负数。
    return diff <= 0 ? 0 : (diff ~/ 60000);
  }

  /// 4G 信号档位（0~31，31 最强）。
  ///
  /// `4g_rssi` 是模组已经换算好的等级值，**不是 dBm、没有正负号**，
  /// 20 就是 20，越大越好。优先取心跳 rawPayload，取不到用台账
  /// lastStatusJson 兜底；两处都没有返回 null（区别于真实的 0 档）。
  int? get rssiValue {
    final fromHeartbeat = (rawPayload['4g_rssi'] as num?)?.toInt();
    if (fromHeartbeat != null) return fromHeartbeat;
    final status = ledger['lastStatusJson']?.toString() ?? '';
    if (status.isNotEmpty) {
      try {
        final json = jsonDecode(status);
        if (json is Map) {
          final v = (json['4g_rssi'] as num?)?.toInt();
          if (v != null) return v;
        }
      } catch (_) {}
    }
    return null;
  }

  bool get hasSignal => rssiValue != null;

  /// 取不到时为 0，调用方先用 [hasSignal] 判断，别拿 0 当合格。
  int get rssi => rssiValue ?? 0;

  String get firmware {
    final fromHeartbeat = rawPayload['deviceVer']?.toString() ?? '';
    if (fromHeartbeat.isNotEmpty) return fromHeartbeat;
    return ledger['firmwareVersion']?.toString() ?? '';
  }

  /// 电量百分比，未知返回 -1。
  int get batteryPercent => (ledger['batteryPercent'] as num?)?.toInt() ?? -1;

  String get chargeStatus => ledger['chargeStatus']?.toString() ?? '';
}

class RecordingInfo {
  final int id;
  final String sn;
  final String fileName;
  final int sampleRate;
  final int createTime;
  final int uploadTime;

  const RecordingInfo({
    required this.id,
    required this.sn,
    required this.fileName,
    required this.sampleRate,
    required this.createTime,
    required this.uploadTime,
  });

  factory RecordingInfo.fromJson(Map<String, dynamic> json) => RecordingInfo(
        id: (json['id'] as num).toInt(),
        sn: json['sn']?.toString() ?? '',
        fileName: json['fileName']?.toString() ?? '',
        sampleRate: (json['sampleRate'] as num?)?.toInt() ?? 0,
        createTime: (json['createTime'] as num?)?.toInt() ?? 0,
        uploadTime: (json['uploadTime'] as num?)?.toInt() ?? 0,
      );
}

class CommandAck {
  final int id;
  final String command;
  final int status;
  final String? failReason;
  final int createTime;

  const CommandAck({
    required this.id,
    required this.command,
    required this.status,
    required this.failReason,
    required this.createTime,
  });

  // 平台存在 status=3 但 failReason 是失败文案（如"15s 未收到 ACK"）的假成功记录，
  // 必须把这类排除掉，否则会把失败误判为通过。
  bool get _hasFailText {
    final r = failReason?.trim() ?? '';
    return r.isNotEmpty && !r.contains('成功');
  }

  bool get success => status == 3 && !_hasFailText;
  bool get failed => (status == 2 || status == 4 || _hasFailText) && !success;
  bool get settled => success || failed;

  factory CommandAck.fromJson(Map<String, dynamic> json) => CommandAck(
        id: (json['id'] as num?)?.toInt() ?? 0,
        command: json['command']?.toString() ?? '',
        status: (json['status'] as num?)?.toInt() ?? 0,
        failReason: json['failReason']?.toString(),
        createTime: (json['createTime'] as num?)?.toInt() ?? 0,
      );
}

class TestRecord {
  final String sn;
  final String result;
  final String audioResult;
  final double audioMetric;
  final double peakFrequency;
  final DateTime createdAt;
  final Map<String, dynamic> heartbeat;

  const TestRecord({
    required this.sn,
    required this.result,
    required this.audioResult,
    required this.audioMetric,
    required this.peakFrequency,
    required this.createdAt,
    required this.heartbeat,
  });

  Map<String, dynamic> toJson() => {
        'sn': sn,
        'result': result,
        'audioResult': audioResult,
        'audioMetric': audioMetric,
        'peakFrequency': peakFrequency,
        'createdAt': createdAt.toIso8601String(),
        'heartbeat': heartbeat,
      };

  factory TestRecord.fromJson(Map<String, dynamic> json) => TestRecord(
        sn: json['sn']?.toString() ?? '',
        result: json['result']?.toString() ?? '',
        audioResult: json['audioResult']?.toString() ?? '',
        audioMetric: (json['audioMetric'] as num?)?.toDouble() ?? 0,
        peakFrequency: (json['peakFrequency'] as num?)?.toDouble() ?? 0,
        createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
            DateTime.now(),
        heartbeat: Map<String, dynamic>.from(json['heartbeat'] ?? {}),
      );
}

class CommandBatchRecord {
  final String id;
  final String command;
  final DateTime createdAt;
  final List<Map<String, dynamic>> rows;

  const CommandBatchRecord({
    required this.id,
    required this.command,
    required this.createdAt,
    required this.rows,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'command': command,
        'createdAt': createdAt.toIso8601String(),
        'rows': rows,
      };

  factory CommandBatchRecord.fromJson(Map<String, dynamic> json) =>
      CommandBatchRecord(
        id: json['id']?.toString() ?? '',
        command: json['command']?.toString() ?? '',
        createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
            DateTime.now(),
        rows: List<Map<String, dynamic>>.from(json['rows'] ?? const []),
      );
}
