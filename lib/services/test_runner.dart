import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/config.dart';
import '../core/logger.dart';
import '../data/api_client.dart';
import '../data/models.dart';
import '../data/record_store.dart';
import 'audio_service.dart';

enum StepStatus { pending, running, pass, fail, skipped }

/// 一条标准指令的下发 + 回执结果。
class _CmdResult {
  final DispatchOutcome outcome;
  final CommandAck? ack;
  final bool rejected;
  final String? error;

  const _CmdResult({
    required this.outcome,
    this.ack,
    required this.rejected,
    this.error,
  });

  bool get success => ack?.success == true;
}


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
    '设置开机不录音',
    '下发结束录音（清场）',
    '读取心跳报文',
    '4G 信号强度',
    '下发前延时',
    '下发开始录音',
    '播放 1kHz 正弦波',
    '下发结束录音',
    '等待录音回传',
    '自动音频分析',
  ];

  /// 「自动音频分析」在列表里的下标，页面用它判断哪一行可以点开试听。
  static int get audioStepIndex => stepNames.indexOf('自动音频分析');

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
            final platformOffline = device.heartbeat['onlineStatus'] == 2;
            if (platformOffline) {
              emit(i, status: StepStatus.fail,
                  detail: '平台标记该设备离线（onlineStatus=2），请检查设备电源与 4G 网络');
              failed = true;
            } else if (age < 0) {
              // 心跳表为空：设备可能刚注册还没上报过，台账里也可能没有 lastHeartbeatTime。
              emit(i, status: StepStatus.fail,
                  detail: '没有查到任何心跳记录，设备可能从未联网或 SM 码不属于本平台');
              failed = true;
            } else if (age > 5) {
              // 平台的 onlineStatus 不实时（实测一天前的心跳依然是 1），只能自己算。
              emit(i, status: StepStatus.fail,
                  detail: '设备最新心跳是 $age 分钟前，已超过 5 分钟，判定离线。\n'
                      '请让设备重新上电/连上 4G 网络后重试。');
              failed = true;
            } else {
              emit(i, status: StepStatus.pass,
                  detail: '在线 | deviceId=${device.deviceId} | 租户=${device.tenantId} | '
                      '最新心跳 $age 分钟前');
            }
            break;
          case 1:
            // 「设置开机不录音」在平台上是标准指令：
            //   切换录音模式 + params {"recordMode":"REC_OFFLINE"}
            // 平台侧对本协议有指令白名单，名字写成「设置开机不录音」会被拒：
            //   「设备协议暂不支持该指令」（实测）。
            final r1 = await _sendAndAck(
              device: device!,
              sn: sn,
              command: '切换录音模式',
              params: '{"recordMode":"REC_OFFLINE"}',
            );
            if (r1.success) {
              emit(i, status: StepStatus.pass,
                  detail: '已切换为开机不录音（REC_OFFLINE）| 平台=${r1.outcome.platformName}');
            } else {
              emit(i, status: StepStatus.fail, detail: r1.error ?? '设置开机不录音失败');
              failed = true;
            }
            break;
          case 2:
            // 清场：先确保设备当前不在录音，否则下面「开始录音」的判定会被干扰。
            final r2 = await _sendAndAck(device: device!, sn: sn, command: '结束录音');
            if (r2.success) {
              // 记下当前最新录音 id，之后新增的才算是本轮录的。
              baselineAudioId = await api.latestRecordingId(sn, device!.tenantId);
              emit(i, status: StepStatus.pass,
                  detail: '设备已停止录音（清场完成）| 基线录音 #$baselineAudioId');
            } else {
              emit(i, status: StepStatus.fail, detail: r2.error ?? '结束录音（清场）失败');
              failed = true;
            }
            break;
          case 3:
            // ── 策略（2026-12-11 起）：不主动下发任何心跳指令，只读设备自己上报的心跳 ──
            // 原因：自定义指令 dataType=131 在新平台拿不到 ACK（实测 0/22 成功），
            // 设备也只有约 1/4 概率补报，等它不可靠。
            //
            // 真正需要的是一条 dataType=002 的完整报文（含 4g_rssi / IMEI / ICCID /
            // 固件 / 电量 / 录音状态），而且必须是 5 分钟内的，才算当前状态。
            // 设备 002 报文间隔实测 39~211 秒，所以正常在线时 5 分钟内必有。
            var d = device!;
            var ageSec = d.fullHeartbeatAgeSeconds;
            var waited = 0;
            while ((!d.hasFullHeartbeat || ageSec > 300) && waited < 40) {
              emit(i, status: StepStatus.running,
                  detail: '等待设备上报完整心跳报文…已等 ${waited}s（数据 39~211 秒一条）');
              await Future<void>.delayed(const Duration(seconds: 5));
              waited += 5;
              d = await api.queryDevice(sn);
              device = d;
              ageSec = d.fullHeartbeatAgeSeconds;
            }
            if (!d.hasFullHeartbeat) {
              emit(i, status: StepStatus.fail,
                  detail: '没找到完整心跳报文（dataType=002）。\n'
                      '设备只上报了精简心跳（dataType=001，不含 4G 信号）。\n'
                      '→ 确认设备固件是否正常上报 002 报文，或稍后重试。');
              failed = true;
            } else if (ageSec > 300) {
              emit(i, status: StepStatus.fail,
                  detail: '最近一条完整心跳是 ${ageSec ~/ 60} 分 ${ageSec % 60} 秒前，'
                      '超过 5 分钟，不能代表当前状态。\n'
                      '→ 设备可能已离线/4G 掉网，请检查后重试。');
              failed = true;
            } else {
              heartbeat = Map<String, dynamic>.from(d.rawPayload);
              AppLogger.instance.info('心跳报文（${ageSec}s 前）：${jsonEncode(d.rawPayload)}');
              emit(i, status: StepStatus.pass,
                  detail: '完整报文 ${ageSec}s 前 | 信号 ${d.signalLabel} 档 | '
                      '电量 ${d.remainPower}% | 固件 ${d.firmware}'
                      '${d.imei.isEmpty ? '' : ' | IMEI ${d.imei}'}'
                      '${d.recordStatus >= 0 ? ' | 录音状态 ${d.recordStatus}' : ''}');
            }
            break;
          case 4:
            // 先确保手上有一条 002 报文，否则没有信号值可判。
            var cur = device!;
            if (!cur.hasFullHeartbeat) {
              cur = await api.queryDevice(sn);
              device = cur;
            }
            if (!cur.hasFullHeartbeat) {
              emit(i, status: StepStatus.fail, detail: '没有心跳报文，取不到 4G 信号强度');
              failed = true;
              break;
            }
            // 4g_rssi 是模组换算好的档位（0~31，31 最强），不是 dBm，没有正负号。
            // 判定：rssi >= 阈值 即合格，默认阈值 20。
            final rssi = cur.rssiValue;
            if (rssi == null) {
              emit(i, status: StepStatus.fail, detail: '心跳报文里没有 4g_rssi 字段，取不到信号强度');
              failed = true;
              break;
            }
            final grade = rssi.clamp(0, 31).toInt();
            if (grade >= config.rssiThreshold) {
              emit(i, status: StepStatus.pass,
                  detail: '信号 $grade/31 ≥ ${config.rssiThreshold} 档（信号良好）');
            } else {
              emit(i, status: StepStatus.fail,
                  detail: '信号 $grade/31 < ${config.rssiThreshold} 档，信号偏弱');
              failed = true;
            }
            break;
          case 5:
            // 静置延时：刚下完「结束录音」、刚刷过心跳就立刻开始录音，设备可能还没收尾。
            // 到底留几秒最合适现场还没定论，先按配置走（默认 1 秒，可在配置容器里改）。
            final delaySec = config.preRecordDelaySeconds;
            if (delaySec <= 0) {
              emit(i, status: StepStatus.pass, detail: '配置为 0 秒，不延时');
              break;
            }
            for (var remain = delaySec; remain > 0; remain--) {
              emit(i, status: StepStatus.running, detail: '静置等待，随后开始录音…', countdown: remain);
              await Future<void>.delayed(const Duration(seconds: 1));
            }
            emit(i, clearCountdown: true, status: StepStatus.pass, detail: '已静置 $delaySec 秒');
            break;
          case 6:
            final startDevice = device!;
            // 「清场」没勾选时这里补取一次基线，避免把旧录音算成本轮的。
            if (baselineAudioId == 0) {
              baselineAudioId = await api.latestRecordingId(sn, startDevice.tenantId);
            }
            final r6 = await _sendAndAck(device: startDevice, sn: sn, command: '开始录音');
            if (r6.success) {
              emit(i, status: StepStatus.pass,
                  detail: '开始录音回执成功 | 平台=${r6.outcome.platformName}');
            } else {
              emit(i, status: StepStatus.fail, detail: r6.error ?? '开始录音失败');
              failed = true;
            }
            break;
          case 7:
            await AudioService.instance.playTone(frequency: 1000, durationMs: config.playDurationMs);
            emit(i, status: StepStatus.pass, detail: '已播放 ${config.playDurationMs ~/ 1000} 秒 / 1000Hz');
            break;
          case 8:
            final stopDevice = device!;
            final r8 = await _sendAndAck(device: stopDevice, sn: sn, command: '结束录音');
            if (r8.success) {
              emit(i, status: StepStatus.pass,
                  detail: '结束录音回执成功 | 平台=${r8.outcome.platformName}');
            } else {
              emit(i, status: StepStatus.fail, detail: r8.error ?? '结束录音失败');
              failed = true;
            }
            break;
          case 9:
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
          case 10:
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

  /// 下发一条标准指令并等它的终结回执，把「成功/失败原因」一次算好。
  ///
  /// 平台拒收时回执是【立即】写入的（实测 0 秒内就有），所以拒收分支只等 6 秒，
  /// 能马上拿到平台原文原因（例如「设备协议暂不支持该指令」）；
  /// 正常分支等 40 秒——设备 ACK 慢的时候实测要 20~25 秒才落库。
  Future<_CmdResult> _sendAndAck({
    required DeviceInfo device,
    required String sn,
    required String command,
    String params = '',
  }) async {
    final baselineId = await api.latestCommandId(sn: sn, visitTenantId: device.tenantId);
    final since = DateTime.now().millisecondsSinceEpoch;
    final outcome = await api.sendStandardCommand(
      deviceId: device.deviceId,
      command: command,
      params: params,
      visitTenantId: device.tenantId,
      sn: sn,
      baselineId: baselineId,
    );
    final rejected = outcome.rejected;
    final ack = await api.waitCommandAck(
      sn: sn,
      sinceMs: since,
      command: command,
      visitTenantId: device.tenantId,
      baselineId: baselineId,
      timeout: rejected ? const Duration(seconds: 6) : const Duration(seconds: 40),
    );
    if (ack?.success == true) {
      return _CmdResult(outcome: outcome, ack: ack, rejected: rejected);
    }
    final error = ack?.failReason ??
        outcome.rejectReason ??
        (rejected
            ? _rejectReason(device, command, outcome.tried)
            : _noAckReason(device, command));
    return _CmdResult(outcome: outcome, ack: ack, rejected: rejected, error: error);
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

