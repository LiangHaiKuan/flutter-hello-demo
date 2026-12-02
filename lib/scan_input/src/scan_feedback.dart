import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// 扫码反馈：成功「响一声 + 震动」；重复 / 被拦截 / 出错「只震动」。
class ScanFeedback {
  ScanFeedback._();

  static final AudioPlayer _player = AudioPlayer();

  static Future<void> success() async {
    vibrate();
    try {
      await _player.stop();
      await _player.play(AssetSource('sounds/scan_beep.wav'));
    } catch (_) {
      // 音频失败不影响扫码（个别机型音频被占用），震动已给出反馈
    }
  }

  static void vibrate() => HapticFeedback.mediumImpact();

  static void error() {
    HapticFeedback.heavyImpact();
    Future.delayed(const Duration(milliseconds: 120), () {
      HapticFeedback.heavyImpact();
    });
  }
}
