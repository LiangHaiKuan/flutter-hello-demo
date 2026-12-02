import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../core/logger.dart';

class AudioAnalysisResult {
  final double metric;
  final double peakFrequency;
  final double overallRms;
  final bool hasSignal;

  const AudioAnalysisResult({
    required this.metric,
    required this.peakFrequency,
    required this.overallRms,
    required this.hasSignal,
  });
}

class AudioService {
  AudioService._();

  static final AudioService instance = AudioService._();
  static const MethodChannel _channel = MethodChannel('c3_4g/native_audio');

  Future<void> playTone({
    int frequency = 1000,
    required int durationMs,
  }) async {
    try {
      await _channel.invokeMethod<bool>('playTone', {
        'frequency': frequency,
        'durationMs': durationMs,
      });
    } on PlatformException catch (e) {
      throw Exception('播放 1kHz 声音失败：${e.message}');
    }
  }

  Future<AudioAnalysisResult> analyzeFile(File file) async {
    final temp = await getTemporaryDirectory();
    final pcmFile = File(
      '${temp.path}/c3_audio_${DateTime.now().millisecondsSinceEpoch}.pcm',
    );
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>('decodeToPcm', {
        'inputPath': file.path,
        'outputPath': pcmFile.path,
      });
      final sampleRate = (info?['sampleRate'] as num?)?.toInt() ?? 48000;
      final channels = (info?['channels'] as num?)?.toInt() ?? 1;
      final bytes = await pcmFile.readAsBytes();
      final sampleCount = bytes.length ~/ 2;
      if (sampleCount < sampleRate) {
        return const AudioAnalysisResult(
          metric: 0,
          peakFrequency: 0,
          overallRms: 0,
          hasSignal: false,
        );
      }

      final maxSamples = math.min(sampleCount, sampleRate * 10);
      final data = Float32List(maxSamples);
      final bd = ByteData.sublistView(bytes);
      var overallSum = 0.0;
      for (var i = 0; i < maxSamples; i++) {
        final value = bd.getInt16(i * 2, Endian.little) / 32768.0;
        data[i] = value;
        overallSum += value * value;
      }
      final overallRms = math.sqrt(overallSum / maxSamples);
      final hasSignal = overallRms > 0.00001;
      if (!hasSignal) {
        return AudioAnalysisResult(
          metric: 0,
          peakFrequency: 0,
          overallRms: overallRms,
          hasSignal: false,
        );
      }

      final analysisSamples = math.min(maxSamples, sampleRate * 3);
      final power1k = _goertzelPower(data, analysisSamples, sampleRate, 1000);
      final rms1k = math.sqrt(2 * power1k / analysisSamples);
      final metric = (rms1k / overallRms).clamp(0.0, 1.0).toDouble();

      var peakFrequency = 1000.0;
      var peakPower = power1k;
      for (var freq = 900; freq <= 1100; freq += 5) {
        final power = _goertzelPower(data, analysisSamples, sampleRate, freq);
        if (power > peakPower) {
          peakPower = power;
          peakFrequency = freq.toDouble();
        }
      }

      AppLogger.instance.info(
        '音频分析：1kHz指标=${metric.toStringAsFixed(4)}，'
        '峰值频率=${peakFrequency.toStringAsFixed(1)}Hz，'
        '整体RMS=${overallRms.toStringAsFixed(5)}',
      );
      return AudioAnalysisResult(
        metric: metric,
        peakFrequency: peakFrequency,
        overallRms: overallRms,
        hasSignal: true,
      );
    } finally {
      if (await pcmFile.exists()) await pcmFile.delete();
    }
  }

  double _goertzelPower(Float32List data, int count, int sampleRate, int frequency) {
    final omega = 2 * math.pi * frequency / sampleRate;
    final coeff = 2 * math.cos(omega);
    var s0 = 0.0;
    var s1 = 0.0;
    var s2 = 0.0;
    for (var i = 0; i < count; i++) {
      s0 = data[i] + coeff * s1 - s2;
      s2 = s1;
      s1 = s0;
    }
    return s1 * s1 + s2 * s2 - coeff * s1 * s2;
  }
}
