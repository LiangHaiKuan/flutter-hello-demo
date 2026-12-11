class AppConfig {
  static const defaultBaseUrl = 'http://39.108.176.89/iot/admin-api';
  static const defaultUsername = 'admin';
  static const defaultPassword = 'LXHL@20260901';
  static const defaultTenantId = '1';

  // C3 量产批次默认协议。若后续出现其它协议，可在这里扩展。
  static const defaultProtocol = 'self4g';
}

class TestConfig {
  /// 4G 信号强度阈值，单位 dBm（负值）。
  /// 设备上报的 4g_rssi 是正数（如 23），实际 dBm = -23。
  /// 判定规则：-rssi >= 阈值 即为信号合格。
  /// 默认 -60 表示"信号强度数值大于 -60 dBm 就算合格"。
  int rssiThreshold;
  int playDurationMs;
  int waitSeconds;
  double audioThreshold;

  TestConfig({
    this.rssiThreshold = -60,
    this.playDurationMs = 2000,
    this.waitSeconds = 10,
    this.audioThreshold = 0.15,
  });

  Map<String, dynamic> toJson() => {
        'rssiThreshold': rssiThreshold,
        'playDurationMs': playDurationMs,
        'waitSeconds': waitSeconds,
        'audioThreshold': audioThreshold,
      };

  factory TestConfig.fromJson(Map<String, dynamic> json) => TestConfig(
        rssiThreshold: (json['rssiThreshold'] as num?)?.toInt() ?? -60,
        playDurationMs: (json['playDurationMs'] as num?)?.toInt() ?? 2000,
        waitSeconds: (json['waitSeconds'] as num?)?.toInt() ?? 10,
        audioThreshold: (json['audioThreshold'] as num?)?.toDouble() ?? 0.15,
      );
}
