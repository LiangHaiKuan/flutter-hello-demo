import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/config.dart';
import '../core/logger.dart';
import '../data/api_client.dart';
import '../data/models.dart';
import '../data/record_store.dart';
import 'audio_service.dart';

enum StepStatus { pending, running, pass, fail, skipped }

class TestStepState {
  final String name;
  bool enabled;
  StepStatus status;
  String detail;
  int? countdown;

  TestStepState(this.name, {this.enabled = true, this.status = StepStatus.pending, this.detail = '', this.countdown});
}

class TestRunResult {
  final bool passed;
  final DeviceInfo device;
  final Map<String, dynamic> heartbeat;
  final AudioAnalysisResult? audio;
  final File? audioFile;

  const TestRunResult({
    required this.passed,
    required this.device,
    required this.heartbeat,
    this.audio,
    this.audioFile,
  });
}

class TestRunner {
  final ApiClient api;
  final TestConfig config;
  final void Function(int index, TestStepState state) onStep;
  final void Function(String message) onLog;

  TestRunner({
    required this.api,
    required this.config,
    required this.onStep,
    required this.onLog,
  });

  static const stepNames = [
    '设备是否在线',
    '主动下发心跳包',
    '4G 信号强度',
    '下发开始录音',
    '播放 1kHz 正弦波',
    '下发结束录音',
    '等待录音回传',
    '自动音频分析',
  ];

  Future<TestRunResult> run({
    required String sn,
    required List<bool> enabled,
  }) async {
    final states = List.generate(stepNames.length, (i) => TestStepState(stepNames[i], enabled: enabled[i]));
    void emit(int i, {StepStatus? status, String? detail, int? countdown, bool clearCountdown = false}) {
      final s = states[i];
      if (status != null) s.status = status;
      if (detail != null) s.detail = detail;
      if (clearCountdown) {
        s.countdown = null;
      } else if (countdown != null) {
        s.countdown = countdown;
      }
      onStep(i, s);
    }

    var failed = false;
    DeviceInfo? device;
    Map<String, dynamic> heartbeat = {};
    AudioAnalysisResult? analysis;
    File? audioFile;
    var baselineAudioId = 0;

    for (var i = 0; i < states.length; i++) {
      if (failed) {
        emit(i, status: StepStatus.skipped, detail: '前置步骤失败，已跳过');
        continue;
      }
      if (!states[i].enabled) {
        emit(i, status: StepStatus.skipped, detail: '未勾选，不参与判定');
        continue;
      }
      emit(i, status: StepStatus.running, detail: '执行中…');
      try {
        switch (i) {
          case 0:
            device = await api.queryDevice(sn);
            heartbeat = Map<String, dynamic>.from(device.rawPayload);
            if (!device.online) {
              emit(i, status: StepStatus.fail, detail: '设备不在线');
              failed = true;
            } else {
              emit(i, status: StepStatus.pass, detail: '在线 | deviceId=${device.deviceId} | 租户=${device.tenantId}');
            }
            break;
          case 1:
            final d = device!;
            final baselineId = await api.latestCommandId(sn: sn, visitTenantId: d.tenantId);
            final since = DateTime.now().millisecondsSinceEpoch;
            await api.sendCustomCommand(device: d, dataType: '131');
            final ack = await api.waitCommandAck(
              sn: sn,
              sinceMs: since,
              command: '自定义指令',
              visitTenantId: d.tenantId,
              baselineId: baselineId,
            );
            if (ack == null) {
              emit(i, status: StepStatus.fail, detail: '心跳指令超时未收到回执');
              failed = true;
            } else if (!ack.success) {
              emit(i, status: StepStatus.fail, detail: ack.failReason ?? '心跳指令失败');
              failed = true;
            } else {
              emit(i, status: StepStatus.pass, detail: '心跳指令回执成功');
            }
            break;
          case 2:
            final rssi = device!.rssi;
            if (rssi >= config.rssiThreshold) {
              emit(i, status: StepStatus.pass, detail: '$rssi ≥ ${config.rssiThreshold}');
            } else {
              emit(i, status: StepStatus.fail, detail: '$rssi < ${config.rssiThreshold}，信号偏弱');
              failed = true;
            }
            break;
          case 3:
            final startDevice = device!;
            baselineAudioId = await api.latestRecordingId(sn, startDevice.tenantId);
            final baselineId = await api.latestCommandId(sn: sn, visitTenantId: startDevice.tenantId);
            final since = DateTime.now().millisecondsSinceEpoch;
            await api.sendStandardCommand(
              deviceId: startDevice.deviceId, command: '开始录音', visitTenantId: startDevice.tenantId);
            final ack = await api.waitCommandAck(
              sn: sn,
              sinceMs: since,
              command: '开始录音',
              visitTenantId: startDevice.tenantId,
              baselineId: baselineId,
            );
            if (ack?.success == true) {
              emit(i, status: StepStatus.pass, detail: '开始录音回执成功');
            } else {
              emit(i, status: StepStatus.fail, detail: ack?.failReason ?? '开始录音超时');
              failed = true;
            }
            break;
          case 4:
            await AudioService.instance.playTone(frequency: 1000, durationMs: config.playDurationMs);
            emit(i, status: StepStatus.pass, detail: '已播放 ${config.playDurationMs ~/ 1000} 秒 / 1000Hz');
            break;
          case 5:
            final stopDevice = device!;
            final baselineId = await api.latestCommandId(sn: sn, visitTenantId: stopDevice.tenantId);
            final since = DateTime.now().millisecondsSinceEpoch;
            await api.sendStandardCommand(
              deviceId: stopDevice.deviceId, command: '结束录音', visitTenantId: stopDevice.tenantId);
            final ack = await api.waitCommandAck(
              sn: sn,
              sinceMs: since,
              command: '结束录音',
              visitTenantId: stopDevice.tenantId,
              baselineId: baselineId,
            );
            if (ack?.success == true) {
              emit(i, status: StepStatus.pass, detail: '结束录音回执成功');
            } else {
              emit(i, status: StepStatus.fail, detail: ack?.failReason ?? '结束录音超时');
              failed = true;
            }
            break;
          case 6:
            final waitDevice = device!;
            RecordingInfo? found;
            for (var remain = config.waitSeconds; remain > 0; remain--) {
              emit(i, status: StepStatus.running, detail: '轮询录音文件…', countdown: remain);
              final list = await api.queryRecordings(sn, tenantId: waitDevice.tenantId);
              for (final item in list) {
                if (item.id > baselineAudioId) {
                  found = item;
                  break;
                }
              }
              if (found != null) break;
              await Future<void>.delayed(const Duration(seconds: 1));
            }
            emit(i, clearCountdown: true);
            if (found == null) {
              emit(i, status: StepStatus.fail, detail: '等待 ${config.waitSeconds} 秒后仍未发现新录音');
              failed = true;
            } else {
              final temp = await getTemporaryDirectory();
              audioFile = File('${temp.path}/C3_${sn}_${found.id}.${_ext(found.fileName)}');
              await api.downloadAudio(audioId: found.id, tenantId: waitDevice.tenantId, output: audioFile);
              emit(i, status: StepStatus.pass, detail: '已获取录音 #${found.id} | ${found.fileName}');
            }
            break;
          case 7:
            if (audioFile == null) {
              emit(i, status: StepStatus.fail, detail: '没有可分析的音频文件');
              failed = true;
            } else {
              analysis = await AudioService.instance.analyzeFile(audioFile);
              if (!analysis.hasSignal) {
                emit(i, status: StepStatus.fail, detail: '音频无声，请检查麦克风或距离');
                failed = true;
              } else if (analysis.metric < config.audioThreshold) {
                emit(i, status: StepStatus.fail, detail: '1kHz 指标 ${analysis.metric.toStringAsFixed(3)} < ${config.audioThreshold}，麦克风可能异常或距离过远');
                failed = true;
              } else {
                emit(i, status: StepStatus.pass, detail: '1kHz 指标 ${analysis.metric.toStringAsFixed(3)} | 峰值 ${analysis.peakFrequency.toStringAsFixed(0)}Hz（点击试听）');
              }
            }
            break;
        }
      } catch (e) {
        AppLogger.instance.error('步骤「${states[i].name}」异常：$e');
        emit(i, status: StepStatus.fail, detail: '$e');
        failed = true;
      }
    }

    final passed = !failed && states.where((s) => s.enabled).every((s) => s.status == StepStatus.pass);
    final d = device ?? await api.queryDevice(sn);
    heartbeat = Map<String, dynamic>.from(d.rawPayload);
    final audioResult = analysis == null
        ? '未分析'
        : !analysis.hasSignal
            ? '无声'
            : analysis.metric >= config.audioThreshold
                ? '通过'
                : '失败';
    await RecordStore.instance.addTestRecord(TestRecord(
      sn: sn,
      result: passed ? 'PASS' : 'FAIL',
      audioResult: audioResult,
      audioMetric: analysis?.metric ?? 0,
      peakFrequency: analysis?.peakFrequency ?? 0,
      createdAt: DateTime.now(),
      heartbeat: heartbeat,
    ));
    onLog(passed ? '设备 $sn 测试通过' : '设备 $sn 测试失败');
    return TestRunResult(
      passed: passed,
      device: d,
      heartbeat: heartbeat,
      audio: analysis,
      audioFile: audioFile,
    );
  }

  String _ext(String name) {
    final i = name.lastIndexOf('.');
    return i >= 0 ? name.substring(i + 1) : 'ogg';
  }
}

