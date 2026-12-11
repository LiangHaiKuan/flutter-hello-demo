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
    '指令通道探活',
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
            final age = device.heartbeatAgeMinutes;
            if (!device.online) {
              emit(i, status: StepStatus.fail, detail: '设备不在线');
              failed = true;
            } else if (age > 10) {
              // 心跳超时说明设备实际已掉线。平台的 onlineStatus 字段不实时更新
              // （实测 67 分钟前的心跳依然是 1），必须自己算时间差。
              emit(i, status: StepStatus.fail,
                  detail: '设备心跳已 $age 分钟未更新，实际已掉线，请让设备重新上电/连上 MQTT');
              failed = true;
            } else {
              emit(i, status: StepStatus.pass,
                  detail: '在线 | deviceId=${device.deviceId} | 租户=${device.tenantId} | '
                      '${age < 0 ? '暂无心跳时间戳' : '$age 分钟前心跳'}');
            }
            break;
          case 1:
            // ── 这里原本发的是自定义指令 dataType=131「主动心跳」，2026-12-11 实测不可用 ──
            // 症状（平台 /iot/command/page 的历史记录）：
            //   iot 实例(39 新平台)  dataType=131  成功 0 / 失败 22，失败原因一律
            //   "指令下发失败（15s 未收到 ACK）"；
            //   同一个接口发 dataType=110 成功 3 / 失败 2；
            //   旧 sit 实例发 131 成功 19 / 失败 19。
            // 也就是说：下发这一端一直是通的（接口回 success=1），断的是"设备 → 平台"
            // 的 ACK 通道，平台 15 秒后自己补一条 timeout，不是 App 的问题。
            // 另外设备收到 131 后也不一定补心跳（实测连续 8 次只补了 2 次）。
            //
            // 所以探活判据换成一条无副作用的标准指令：平台对标准指令的 ACK 很稳
            // （实测 00890/00896/00898 全部 1.2~4.5 秒回 status=3）。
            final d = device!;
            final baseHeartbeatId = await api.latestHeartbeatId(sn);
            final baselineId = await api.latestCommandId(sn: sn, visitTenantId: d.tenantId);
            final since = DateTime.now().millisecondsSinceEpoch;
            final outcome = await api.sendStandardCommand(
              deviceId: d.deviceId,
              command: '获取HTTP配置',
              visitTenantId: d.tenantId,
              sn: sn,
              baselineId: baselineId,
            );
            final rejected = outcome.rejected;
            final ack = await api.waitCommandAck(
              sn: sn,
              sinceMs: since,
              command: '获取HTTP配置',
              visitTenantId: d.tenantId,
              baselineId: baselineId,
              timeout: rejected ? const Duration(seconds: 6) : const Duration(seconds: 12),
            );
            if (ack?.success == true) {
              final hbNow = await api.latestHeartbeatId(sn);
              if (hbNow > baseHeartbeatId) {
                try {
                  device = await api.queryDevice(sn);
                  heartbeat = Map<String, dynamic>.from(device.rawPayload);
                } catch (_) {}
              }
              emit(i, status: StepStatus.pass,
                  detail: '探活指令已送达并回执（${outcome.platformName}）'
                      '${hbNow > baseHeartbeatId ? ' | 心跳同步刷新' : ''}');
            } else if (rejected) {
              emit(i, status: StepStatus.fail,
                  detail: _rejectReason(d, '获取HTTP配置', outcome.tried));
              failed = true;
            } else {
              emit(i, status: StepStatus.fail,
                  detail: ack?.failReason ?? _noAckReason(d, '获取HTTP配置'));
              failed = true;
            }
            break;
          case 2:
            // 设备上报的 4g_rssi 是正数（模数），实际 dBm = -rssi。
            // 阈值也是负值语义（默认 -60），判定 -rssi >= 阈值 为合格。
            final rssi = device!.rssi;
            final dbm = -rssi;
            if (dbm >= config.rssiThreshold) {
              emit(i, status: StepStatus.pass, detail: '$dbm dBm ≥ ${config.rssiThreshold} dBm（信号合格）');
            } else {
              emit(i, status: StepStatus.fail, detail: '$dbm dBm < ${config.rssiThreshold} dBm，信号偏弱');
              failed = true;
            }
            break;
          case 3:
            final startDevice = device!;
            baselineAudioId = await api.latestRecordingId(sn, startDevice.tenantId);
            final baselineId = await api.latestCommandId(sn: sn, visitTenantId: startDevice.tenantId);
            final since = DateTime.now().millisecondsSinceEpoch;
            final outcome = await api.sendStandardCommand(
              deviceId: startDevice.deviceId,
              command: '开始录音',
              visitTenantId: startDevice.tenantId,
              sn: sn,
              baselineId: baselineId,
            );
            // 平台拒收时回执是【立即】写入的（实测 0 秒内就有），
            // 所以用短超时去取，就能拿到平台的原文原因，不用干等 25 秒。
            final rejected = outcome.rejected;
            final ack = await api.waitCommandAck(
              sn: sn,
              sinceMs: since,
              command: '开始录音',
              visitTenantId: startDevice.tenantId,
              baselineId: baselineId,
              timeout: rejected ? const Duration(seconds: 6) : const Duration(seconds: 40),
            );
            if (ack?.success == true) {
              emit(i, status: StepStatus.pass,
                  detail: '开始录音回执成功 | 平台=${outcome.platformName}');
            } else {
              emit(i, status: StepStatus.fail,
                  detail: ack?.failReason ??
                      outcome.rejectReason ??
                      (rejected
                          ? _rejectReason(startDevice, '开始录音', outcome.tried)
                          : _noAckReason(startDevice, '开始录音')));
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
            final outcome = await api.sendStandardCommand(
              deviceId: stopDevice.deviceId,
              command: '结束录音',
              visitTenantId: stopDevice.tenantId,
              sn: sn,
              baselineId: baselineId,
            );
            final rejected = outcome.rejected;
            final ack = await api.waitCommandAck(
              sn: sn,
              sinceMs: since,
              command: '结束录音',
              visitTenantId: stopDevice.tenantId,
              baselineId: baselineId,
              timeout: rejected ? const Duration(seconds: 6) : const Duration(seconds: 40),
            );
            if (ack?.success == true) {
              emit(i, status: StepStatus.pass,
                  detail: '结束录音回执成功 | 平台=${outcome.platformName}');
            } else {
              emit(i, status: StepStatus.fail,
                  detail: ack?.failReason ??
                      outcome.rejectReason ??
                      (rejected
                          ? _rejectReason(stopDevice, '结束录音', outcome.tried)
                          : _noAckReason(stopDevice, '结束录音')));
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

  /// 所有平台都拒收时给出的诊断文案。
  ///
  /// 已实测确认的机制：多个平台入口**共用同一个数据库**（心跳/回执/录音两边都能查），
  /// 但各自有**独立的 MQTT broker**。设备只连其中一套，向错误的平台下发会被平台
  /// 在下发阶段直接拒收（failed=1），消息根本没进 MQTT，设备收不到。
  /// 所以"所有平台都拒收"意味着该设备连的平台还没被加进 App。
  String _rejectReason(DeviceInfo device, String command, List<String> tried) {
    final list = tried.isEmpty ? '（无可用平台）' : tried.join(' / ');
    return '所有平台都拒收了「$command」，指令没能送到设备。\n'
        '设备心跳正常（deviceId=${device.deviceId}，租户=${device.tenantId}），'
        '说明它在线但连的是另一个平台的 MQTT。\n'
        '已尝试平台：$list\n'
        '→ 请到「更多 → 平台管理」添加该设备所属平台（或让设备重新上电并连到已配置的平台）后重试。';
  }

  /// 下发被平台收下了，但设备迟迟不回执。
  ///
  /// 2026-12 实测：设备掉电/进入省电时平台会先返回 success=1（消息已投递），
  /// 之后回执停在 status=0 或 15s 后写「指令下发失败（15s 未收到 ACK）」。
  String _noAckReason(DeviceInfo device, String command) {
    final age = device.heartbeatAgeMinutes;
    final battery = device.batteryPercent;
    final batteryText = battery >= 0 ? '，电量 $battery%' : '';
    return '指令已送达平台，但 40 秒内没收到设备回执「$command」。\n'
        '设备最后一次心跳是 $age 分钟前$batteryText'
        '（deviceId=${device.deviceId}，固件 ${device.firmware.isEmpty ? '未知' : device.firmware}）。\n'
        '→ 多半是设备已掉电/离线或 MQTT 正在重连，请现场检查设备电源与网络后重试。';
  }
}

