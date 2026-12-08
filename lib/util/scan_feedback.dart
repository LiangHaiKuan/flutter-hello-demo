import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 扫码反馈：成功「响一声 + 震动」；重复 / 被过滤 / 出错「只震动」。
///
/// - 提示音：assets/sounds/scan_beep.wav（0.15s @ 1800Hz，随 App 打包）；
/// - 震动：HapticFeedback（系统级，无需权限）；
/// - 播放器全局复用一个实例，播放前 stop 防止连续扫码时叠音。
/// ═══════════════════════════════════════════════════════════════════
class ScanFeedback {
  ScanFeedback._();

  static final AudioPlayer _player = AudioPlayer();

  /// 扫码成功：响一声 + 震动。
  static Future<void> success() async {
    vibrate();
    try {
      await _player.stop();
      await _player.play(AssetSource('sounds/scan_beep.wav'));
    } catch (_) {
      // 音频失败不影响扫码流程（比如个别机型音频被占用），震动已给出反馈
    }
  }

  /// 重复 / 未通过过滤 / 出错：只震动不响。
  static void vibrate() {
    HapticFeedback.mediumImpact();
  }

  /// 更强的错误震动（连震两下）。
  static void error() {
    HapticFeedback.heavyImpact();
    Future.delayed(const Duration(milliseconds: 120), () {
      HapticFeedback.heavyImpact();
    });
  }
}
