import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'a4_log.dart';

/// 语音播报器：直接调用**操作系统自带的 TTS 引擎**（Android 的
/// 「文字转语音」），不需要额外音频文件，也不联网。
///
/// 产线用途：
/// - 每台设备结束 → 播报「成功」/「失败」；
/// - 全部设备结束 → 先播上一台的「成功/失败」，紧接着播「全部OTA结束」。
///
/// 三个关键行为：
/// 1. **串行队列**：后一条一定等前一条播完再播，保证「成功」→「全部OTA结束」
///    的先后顺序不会被打断（TTS 默认后一句会掐掉前一句）；
/// 2. **最短时长**：每条至少占用 [defaultMinDuration]（默认 2 秒），并把语速
///    调慢，确保嘈杂车间里能被听见、时长 > 2 秒；
/// 3. **降级兜底**：手机没装中文语音包时，自动退化为「系统提示音 + 强震动」
///    重复 3 次（约 2 秒），不会静默失败。
///
/// 说明：调用方（OTA 队列）只负责 [announce]，本类内部异步排队，
/// 不会阻塞升级流程。
class VoiceAnnouncer {
  VoiceAnnouncer._();

  /// 全局单例（TTS 引擎初始化有成本，整个 App 只建一次）。
  static final VoiceAnnouncer instance = VoiceAnnouncer._();

  /// 每条播报的最短占用时长——产线要求"提示音 > 2 秒"。
  static const Duration defaultMinDuration = Duration(seconds: 2);

  FlutterTts? _tts;
  bool _inited = false;
  bool _chineseAvailable = true;

  /// 串行队列尾：新任务挂在上一条后面，保证播报顺序。
  Future<void> _tail = Future<void>.value();

  /// 是否正在播报（供 UI 显示小图标，可选）。
  bool get isReady => _tts != null;

  /// 入队一条播报。**立即返回**，不阻塞调用方。
  ///
  /// [minDuration] 为该条播报最少占用时长（不足会等待补齐）。
  /// [slowRate] 语速（0~1，越小越慢；默认 0.45，约 1 秒/4 字）。
  void announce(
    String text, {
    Duration minDuration = defaultMinDuration,
    double slowRate = 0.45,
  }) {
    final t = text.trim();
    if (t.isEmpty) return;
    _tail = _tail.then((_) => _speakOnce(t, minDuration, slowRate)).catchError(
      (Object e) {
        A4Log.stage('⚠️ 语音播报异常: $e');
      },
    );
  }

  /// 预热引擎（可选：提前调一次，让第一台结束时的播报不用等引擎初始化）。
  Future<void> warmUp() => _ensureInit();

  // -------------------- 内部实现 --------------------

  Future<void> _speakOnce(String text, Duration min, double rate) async {
    final sw = Stopwatch()..start();
    await _ensureInit();

    final tts = _tts;
    if (_chineseAvailable && tts != null) {
      A4Log.stage('🔊 语音播报「$text」');
      try {
        await tts.setSpeechRate(rate);
        await tts.stop();
        // awaitSpeakCompletion=true 时，speak 会等真正播完才返回；
        // 个别机型该能力缺失，用 12 秒兜底超时，绝不卡死队列。
        await tts
            .speak(text)
            .timeout(const Duration(seconds: 12), onTimeout: () => null);
      } catch (e) {
        A4Log.stage('⚠️ 语音播报失败（改用提示音）: $e');
        await _fallbackAlert();
      }
    } else {
      A4Log.stage('🔊 语音播报「$text」（无中文语音包，已降级为提示音+震动）');
      await _fallbackAlert();
    }

    // 补齐最短时长（产线要求 > 2 秒）
    final rest = min - sw.elapsed;
    if (rest > Duration.zero) {
      await Future<void>.delayed(rest);
    }
  }

  Future<void> _ensureInit() async {
    if (_inited) return;
    _inited = true;
    try {
      final tts = FlutterTts();
      await tts.setVolume(1.0);
      await tts.setPitch(1.0);
      await tts.setSpeechRate(0.45);
      // 让 speak() 等到播完再返回（Android 支持）；不支持则靠最短时长兜底
      try {
        await tts.awaitSpeakCompletion(true);
      } catch (_) {}

      // 挨个试中文语言标记（不同引擎认的写法不一样）
      String? lang;
      for (final candidate in const ['zh-CN', 'zh_CN', 'zh']) {
        try {
          final ok = await tts.isLanguageAvailable(candidate);
          if (ok == true) {
            lang = candidate;
            break;
          }
        } catch (_) {}
      }

      if (lang == null) {
        _chineseAvailable = false;
        A4Log.stage('⚠️ 系统未安装中文语音包（TTS），语音播报降级为提示音+强震动。'
            '可在「设置 → 无障碍 → 文字转语音」中安装中文语音后重试');
        return;
      }

      await tts.setLanguage(lang);
      try {
        // 注意：该回调签名是 void Function(dynamic)，闭包内不能 return 值
        tts.setErrorHandler((dynamic msg) {
          A4Log.stage('⚠️ 语音引擎报错: $msg');
        });
      } catch (_) {}
      _tts = tts;
      A4Log.stage('🔊 语音播报已就绪（系统 TTS，语言 $lang，语速 0.45）');
    } catch (e) {
      _chineseAvailable = false;
      A4Log.stage('⚠️ 初始化语音播报失败，降级为提示音+强震动: $e');
    }
  }

  /// 降级提示：系统提示音 + 强震动，重复 3 次（约 2 秒）。
  Future<void> _fallbackAlert() async {
    for (var i = 0; i < 3; i++) {
      try {
        await SystemSound.play(SystemSoundType.alert);
      } catch (_) {}
      try {
        await HapticFeedback.heavyImpact();
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
  }
}
