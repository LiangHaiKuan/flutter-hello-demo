class AppConfig {
  static const defaultBaseUrl = 'http://39.108.176.89/iot/admin-api';
  static const defaultUsername = 'admin';
  static const defaultPassword = 'LXHL@20260901';
  static const defaultTenantId = '1';

  // C3 量产批次默认协议。若后续出现其它协议，可在这里扩展。
  static const defaultProtocol = 'self4g';
}

class TestConfig {
  /// 4G 信号强度阈值，单位是设备自己上报的档位（0~31，31 最强）。
  ///
  /// 4g_rssi 是模组已经换算好的等级值，不是 dBm，没有正负号：
  /// 20 就是 20，越大越好。判定规则：rssi >= 阈值 即为信号合格。
  /// 默认 20，即"≥20 档就算信号良好"。
  int rssiThreshold;
  int playDurationMs;
  int waitSeconds;
  double audioThreshold;

  /// 「下发开始录音」之前的静置延时（秒）。
  ///
  /// 刚下发完「结束录音」/刚刷过心跳时立刻开始录音，设备可能还没收尾完，
  /// 留一点余量更稳。具体多少最合适还没定论，先给 1 秒，现场可调。
  int preRecordDelaySeconds;

  TestConfig({
    this.rssiThreshold = 20,
    this.playDurationMs = 2000,
    this.waitSeconds = 10,
    this.audioThreshold = 0.15,
    this.preRecordDelaySeconds = 1,
  });

  Map<String, dynamic> toJson() => {
        'rssiThreshold': rssiThreshold,
        'playDurationMs': playDurationMs,
        'waitSeconds': waitSeconds,
        'audioThreshold': audioThreshold,
        'preRecordDelaySeconds': preRecordDelaySeconds,
      };

  factory TestConfig.fromJson(Map<String, dynamic> json) => TestConfig(
        rssiThreshold: (json['rssiThreshold'] as num?)?.toInt() ?? 20,
        playDurationMs: (json['playDurationMs'] as num?)?.toInt() ?? 2000,
        waitSeconds: (json['waitSeconds'] as num?)?.toInt() ?? 10,
        audioThreshold: (json['audioThreshold'] as num?)?.toDouble() ?? 0.15,
        preRecordDelaySeconds: (json['preRecordDelaySeconds'] as num?)?.toInt() ?? 1,
      );
}
