import 'package:flutter/services.dart';

/// 扫码反馈：震动提示，不依赖模板音频资源。
class ScanFeedback {
  ScanFeedback._();

  static Future<void> success() async {
    HapticFeedback.mediumImpact();
  }

  static void vibrate() => HapticFeedback.mediumImpact();

  static void error() {
    HapticFeedback.heavyImpact();
    Future.delayed(const Duration(milliseconds: 120), () {
      HapticFeedback.heavyImpact();
    });
  }
}
