import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../data/command_plan.dart';
import '../series/product_series.dart';
import '../util/a4_log.dart';
import 'sn_parser.dart';

/// 统一中文日志（阶段级：始终输出，带 [A4STAGE] 前缀方便过滤）。
void _log(String msg) => A4Log.stage(msg);

/// ═══════════════════════════════════════════════════════════════════
/// 单台设备的「批量下发指令」执行器（不含任何 OTA 逻辑）。
///
/// 流程：
///   扫描定位（按系列策略）→ 连接 → 发现服务 → 定位特征 →
///   订阅通知特征 → 逐条下发指令（可选回包校验）→ 主动断开
///
/// 与 A4 批量 OTA 的差别：
///   - 没有固件、没有版本查询、没有重启回连；
///   - 指令集与 UUID 全部来自「蓝牙参数」容器（每系列独立保存）；
///   - 全部指令校验通过 = 这一台完成 → 立刻断开 → 下一台。
/// ═══════════════════════════════════════════════════════════════════

/// 一台设备下发过程中的阶段。
enum SendStage {
  idle,
  scanning,
  connecting,
  discovering,
  notifying,
  sending,
  done,
}

/// 单台结果。
class SendResult {
  const SendResult({
    required this.success,
    this.errorMessage,
    this.durationMs = 0,
    this.mac = '',
    this.sentCount = 0,
    this.totalCount = 0,
    this.replies = const [],
    this.steps = const [],
  });

  final bool success;
  final String? errorMessage;
  final int durationMs;

  /// 实际连接的 MAC（记录表里备查）。
  final String mac;

  /// 成功下发的指令条数 / 总条数。
  final int sentCount;
  final int totalCount;

  /// 每条指令对应的回包（HEX，可能为空串）。
  final List<String> replies;

  /// 每条指令的「发什么 / 收什么 / 是否通过」明细（数据记录用）。
  final List<CmdStep> steps;

  static SendResult fail(
    String msg, {
    int durationMs = 0,
    String mac = '',
    int sentCount = 0,
    int totalCount = 0,
    List<String> replies = const [],
    List<CmdStep> steps = const [],
  }) =>
      SendResult(
        success: false,
        errorMessage: msg,
        durationMs: durationMs,
        mac: mac,
        sentCount: sentCount,
        totalCount: totalCount,
        replies: replies,
        steps: steps,
      );
}

/// 阶段回调：[stage] 阶段，[sent] 已下发条数，[total] 总条数。
typedef SendProgressListener = void Function(
    SendStage stage, int sent, int total);

/// 一台设备的执行任务快照（队列 → 执行器传参，运行中改配置不影响本次）。
class SendJob {
  SendJob({
    required this.target,
    required this.recordId,
    required this.mode,
    required this.serviceUuid,
    required this.writeUuid,
    required this.notifyUuid,
    required this.commands,
    this.smPrefix = '',
  });

  /// 连接目标：按系列策略解释（SN / 蓝牙名 / MAC）。
  final String target;

  /// 写数据记录时用的标识（T11 用完整 SM 码，通用系列用 MAC）。
  final String recordId;

  /// 怎么找到这台设备。
  final SeriesConnectMode mode;

  /// 记录用 SM 码前缀（仅 bleNamePrefix 模式用来拼完整码）。
  final String smPrefix;

  final String serviceUuid;
  final String writeUuid;
  final String notifyUuid;

  /// 指令快照（已校验过）。
  final List<SendCommand> commands;
}

class DeviceSender {
  // ---- 超时配置 ----
  static const Duration _scanTimeout = Duration(seconds: 20);
  static const Duration _connectTimeout = Duration(seconds: 15);

  /// 单台整体兜底超时（扫描 + 连接 + 下发全部指令）。
  static const Duration overallTimeout = Duration(seconds: 90);

  BluetoothDevice? _device;
  BluetoothCharacteristic? _writeChar;
  BluetoothCharacteristic? _notifyChar;

  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _connSub;

  Completer<SendResult>? _completer;
  Timer? _overallTimer;
  Stopwatch? _sw;
  bool _aborted = false;

  /// 当前正在等待回包的那一条（null = 没在等）。
  _ReplyWaiter? _waiter;

  /// 回包累积缓冲（跨包拼帧：一条回包可能分多次通知到达）。
  final List<int> _rxBuffer = [];

  /// 等待失败的具体原因（超时 / 收到失败指令），用于记录表。
  String? _failReason;

  /// 每步回包（HEX，给记录表）。
  final List<String> _replies = [];

  /// 每条指令的收发明细（给数据记录 / CSV）。
  final List<CmdStep> _steps = [];

  /// 「不校验也收包」时的数据到达回调（收到通知就续一次静默计时）。
  void Function()? _rxHook;

  SendProgressListener? _listener;
  String _mac = '';

  /// 执行一台设备的完整流程。**永远返回结果，不抛异常**（方便队列串联）。
  Future<SendResult> run({
    required SendJob job,
    SendProgressListener? listener,
  }) async {
    final sw = Stopwatch()..start();
    _sw = sw;
    _listener = listener;
    _aborted = false;
    _failReason = null;
    _mac = '';
    _replies.clear();
    _steps.clear();
    _rxBuffer.clear();
    _rxHook = null;
    _completer = Completer<SendResult>();

    _overallTimer?.cancel();
    _overallTimer = Timer(overallTimeout, () {
      if (!_completer!.isCompleted) {
        _finish(SendResult.fail(
          '单台整体超时（${overallTimeout.inSeconds}s）',
          durationMs: sw.elapsedMilliseconds,
          mac: _mac,
        ));
      }
    });

    try {
      // ---- 1. 定位目标设备 ----
      String? remoteId;
      if (job.mode == SeriesConnectMode.macExact) {
        remoteId = normalizeMac(job.target);
        _log('目标为 MAC 直连: $remoteId（跳过扫描）');
      } else {
        _notify(SendStage.scanning, 0, job.commands.length);
        remoteId = await _scanForTarget(job);
      }
      if (_aborted) return _cancelled();
      if (remoteId == null || remoteId.isEmpty) {
        return _finish(SendResult.fail(
          '扫描超时（${_scanTimeout.inSeconds}s），没找到「${job.target}」',
          durationMs: sw.elapsedMilliseconds,
        ));
      }
      _mac = remoteId;

      // ---- 2. 连接 ----
      _notify(SendStage.connecting, 0, job.commands.length);
      // 用 fromId 构造全新对象，避免复用扫描结果的内部状态
      final device = BluetoothDevice.fromId(remoteId);
      _device = device;
      _log('开始连接: $remoteId');
      final connected = await _connect(device);
      if (_aborted) return _cancelled();
      if (!connected) {
        return _finish(SendResult.fail(
          'BLE 连接失败/超时',
          durationMs: sw.elapsedMilliseconds,
          mac: _mac,
        ));
      }
      _log('✅ 已连接: $remoteId');

      // ---- 3. 发现服务 ----
      _notify(SendStage.discovering, 0, job.commands.length);
      try {
        await device.discoverServices();
        _log('发现服务完成，共 ${device.servicesList.length} 个服务');
      } catch (e) {
        return _finish(SendResult.fail(
          '发现服务失败: $e',
          durationMs: sw.elapsedMilliseconds,
          mac: _mac,
        ));
      }
      if (_aborted) return _cancelled();

      // ---- 4. 定位服务 + 写特征 + 通知特征 ----
      final located = _locateChars(
        device,
        serviceUuid: job.serviceUuid,
        writeUuid: job.writeUuid,
        notifyUuid: job.notifyUuid,
      );
      if (located == null) {
        return _finish(SendResult.fail(
          _locateFailReason(job),
          durationMs: sw.elapsedMilliseconds,
          mac: _mac,
        ));
      }
      _writeChar = located.$1;
      _notifyChar = located.$2;
      _log('已定位特征：写入=${located.$1.uuid.str}'
          '${located.$2 == null ? '（无通知特征）' : '，通知=${located.$2!.uuid.str}'}');

      // ---- 5. 订阅通知 ----
      // 只要能定位到通知特征就订阅：**即使没勾选校验，也要把设备真实回包记下来**。
      final needNotify = job.commands.any((c) => c.needReply);
      if (needNotify || _notifyChar != null) {
        _notify(SendStage.notifying, 0, job.commands.length);
        final subErr = await _subscribeNotify();
        if (_aborted) return _cancelled();
        if (subErr != null) {
          // 有指令要校验 → 订阅不上只能认输；纯记录 → 照常下发，只是回包为空
          if (needNotify) {
            return _finish(SendResult.fail(
              subErr,
              durationMs: sw.elapsedMilliseconds,
              mac: _mac,
            ));
          }
          _log('订阅通知失败（本次指令都不校验，继续下发，回包记为空）：$subErr');
        } else {
          _log('✅ 已订阅通知特征，开始下发指令');
        }
      } else {
        _log('设备没有通知特征，也没有指令需要校验：不订阅，直接下发');
      }

      // ---- 6. 逐条下发 ----
      final total = job.commands.length;
      for (var i = 0; i < total; i++) {
        if (_aborted) return _cancelled();
        _notify(SendStage.sending, i, total);
        final cmd = job.commands[i];
        final ok = await _sendOne(cmd, i);
        if (_aborted) return _cancelled();
        if (!ok) {
          _log('❌ 第 ${i + 1}/$total 条失败：${_failReason ?? '未知原因'}');
          return _finish(SendResult.fail(
            _failReason ?? '第 ${i + 1} 条指令失败',
            durationMs: sw.elapsedMilliseconds,
            mac: _mac,
            sentCount: i,
            totalCount: total,
            replies: List<String>.from(_replies),
            steps: List<CmdStep>.from(_steps),
          ));
        }
        _log('✅ 第 ${i + 1}/$total 条通过');
        if (i < total - 1 && cmd.nextDelayMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: cmd.nextDelayMs));
        }
      }

      // ---- 7. 全部通过 → 主动断开 ----
      _log('🎉 全部 $total 条指令下发并校验通过，主动断开，准备下一台');
      return _finish(SendResult(
        success: true,
        durationMs: sw.elapsedMilliseconds,
        mac: _mac,
        sentCount: total,
        totalCount: total,
        replies: List<String>.from(_replies),
        steps: List<CmdStep>.from(_steps),
      ));
    } catch (e) {
      return _finish(SendResult.fail(
        '流程异常: $e',
        durationMs: sw.elapsedMilliseconds,
        mac: _mac,
      ));
    }
  }

  /// 请求中断（队列停止时调用）。会尽快收尾并断开。
  void abort() {
    _aborted = true;
    if (_completer != null && !_completer!.isCompleted) {
      _finish(const SendResult(success: false, errorMessage: '已取消'));
    }
  }

  // -------------------- 扫描定位 --------------------

  Future<String?> _scanForTarget(SendJob job) async {
    final found = Completer<String?>();
    Timer? watchdog;

    await FlutterBluePlus.stopScan();
    await _scanSub?.cancel();
    _scanSub = null;

    _scanSub = FlutterBluePlus.onScanResults.listen((results) {
      if (found.isCompleted) return;
      for (final r in results) {
        if (_isTarget(r, job)) {
          _log('✅ 命中目标「${job.target}」：'
              'MAC=${r.device.remoteId.str}，name=${r.device.platformName}');
          if (!found.isCompleted) found.complete(r.device.remoteId.str);
          return;
        }
      }
    });

    try {
      _log('开始扫描「${job.target}」，超时 ${_scanTimeout.inSeconds}s');
      await FlutterBluePlus.startScan(
        continuousUpdates: true,
        continuousDivisor: 1,
        androidScanMode: AndroidScanMode.lowLatency,
      );
    } catch (e) {
      _log('startScan 失败: $e');
    }

    watchdog = Timer(_scanTimeout, () {
      if (!found.isCompleted) found.complete(null);
    });

    final result = await found.future;
    watchdog.cancel();
    await _scanSub?.cancel();
    _scanSub = null;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    return result;
  }

  /// 判定扫描结果是不是目标设备（各系列唯一的差异点）。
  bool _isTarget(ScanResult r, SendJob job) {
    final target = job.target.trim();
    switch (job.mode) {
      case SeriesConnectMode.snBroadcast:
        return SnParser.fromScanResult(r) == target;
      case SeriesConnectMode.bleNamePrefix:
      case SeriesConnectMode.bleNameExact:
        return r.device.platformName.trim().toUpperCase() ==
            target.toUpperCase();
      case SeriesConnectMode.macExact:
        return r.device.remoteId.str.toUpperCase() ==
            normalizeMac(target).toUpperCase();
    }
  }

  // -------------------- 连接 --------------------

  Future<bool> _connect(BluetoothDevice device) async {
    final done = Completer<bool>();
    await _connSub?.cancel();

    // connectionState 是 BehaviorSubject，订阅瞬间会推当前状态：
    // 若此刻残留 disconnected，会立刻误判失败 → 跳过第一个 disconnected。
    var isFirstEvent = true;
    _connSub = device.connectionState.listen((state) {
      if (isFirstEvent &&
          state == BluetoothConnectionState.disconnected &&
          !done.isCompleted) {
        isFirstEvent = false;
        return;
      }
      isFirstEvent = false;
      if (done.isCompleted) return;
      if (state == BluetoothConnectionState.connected) {
        done.complete(true);
      } else if (state == BluetoothConnectionState.disconnected) {
        done.complete(false);
      }
    });

    try {
      await device.connect(timeout: _connectTimeout, autoConnect: false);
    } catch (e) {
      _log('connect 调用异常: $e');
      if (!done.isCompleted) done.complete(false);
    }

    final connected = await done.future
        .timeout(const Duration(seconds: 3), onTimeout: () => device.isConnected);

    await _connSub?.cancel();
    _connSub = null;

    if (connected) {
      try {
        final mtu = await device.requestMtu(512);
        _log('MTU 已协商: $mtu');
      } catch (e) {
        _log('MTU 协商失败（忽略，用默认 MTU）: $e');
      }
      try {
        await device.requestConnectionPriority(
            connectionPriorityRequest: ConnectionPriority.high);
      } catch (_) {
        // 部分机型不支持，忽略
      }
    }
    return connected;
  }

  // -------------------- 特征定位 / 订阅 --------------------

  /// 按 UUID 找服务和特征。返回 (写特征, 通知特征或 null)；找不到返回 null。
  ///
  /// UUID 比较做了归一化：`FFF0` / `FFF1` 这种 16 位短 UUID 与完整 128 位等价。
  (BluetoothCharacteristic, BluetoothCharacteristic?)? _locateChars(
    BluetoothDevice device, {
    required String serviceUuid,
    required String writeUuid,
    required String notifyUuid,
  }) {
    final wantSvc = normUuid(serviceUuid);
    final wantWrite = normUuid(writeUuid);
    final wantNotify = normUuid(notifyUuid);
    BluetoothCharacteristic? write;
    BluetoothCharacteristic? notify;
    try {
      for (final s in device.servicesList) {
        if (normUuid(s.uuid.str) != wantSvc) continue;
        _log('命中服务 ${s.uuid.str}（${s.characteristics.length} 个特征）');
        for (final c in s.characteristics) {
          final id = normUuid(c.uuid.str);
          if (id == wantWrite) write = c;
          if (wantNotify.isNotEmpty && id == wantNotify) notify = c;
        }
      }
    } catch (e) {
      _log('遍历服务异常: $e');
    }
    if (write == null) return null;
    return (write, notify);
  }

  String _locateFailReason(SendJob job) {
    final svcFound = _device?.servicesList.any(
            (s) => normUuid(s.uuid.str) == normUuid(job.serviceUuid)) ??
        false;
    if (!svcFound) {
      final list =
          _device?.servicesList.map((s) => s.uuid.str).join('、') ?? '（为空）';
      return '设备上没有服务 ${job.serviceUuid}；设备实际服务：$list';
    }
    return '服务 ${job.serviceUuid} 下没有发送目标特征 ${job.writeUuid}';
  }

  /// 订阅通知特征。返回 null = 成功，否则返回中文原因。
  Future<String?> _subscribeNotify() async {
    final ch = _notifyChar;
    if (ch == null) {
      return '有指令需要校验回包，但没找到通知特征（检查第 3 行 UUID 是否填对）';
    }
    try {
      await ch.setNotifyValue(true);
      _notifySub = ch.onValueReceived.listen(_onNotify);
      // onValueReceived 是 BehaviorSubject，订阅瞬间会重放上一条旧值 → 丢掉缓冲
      await Future<void>.delayed(const Duration(milliseconds: 60));
      _rxBuffer.clear();
      return null;
    } catch (e) {
      await _notifySub?.cancel();
      _notifySub = null;
      return '订阅通知特征失败: $e';
    }
  }

  void _onNotify(List<int> data) {
    if (data.isEmpty) return;
    _rxBuffer.addAll(data);
    A4Log.detail('收到通知（${data.length}B）: ${spacedHex(data)}');
    // 不校验的指令也靠这个回调续「收包静默计时」
    _rxHook?.call();

    final w = _waiter;
    if (w == null || w.completer.isCompleted) return;

    final hex = compactHex(_rxBuffer);
    final failNeedle = w.failNeedle;
    final successNeedle = w.successNeedle;

    if (failNeedle != null &&
        failNeedle.isNotEmpty &&
        hex.contains(failNeedle)) {
      _failReason = '${w.stepText}：回包里出现失败指令（${spacedHex(_rxBuffer)}）';
      w.completer.complete(false);
      return;
    }
    if (successNeedle == null || successNeedle.isEmpty) {
      // 只配了「失败指令」：收到任何不含失败内容的回包就算通过
      w.completer.complete(true);
      return;
    }
    if (hex.contains(successNeedle)) {
      w.completer.complete(true);
    }
  }

  // -------------------- 单条下发 --------------------

  Future<bool> _sendOne(SendCommand cmd, int index) async {
    final bytes = cmd.sendBytes;
    final sendHex = spacedHex(bytes);
    _rxBuffer.clear();
    _replies.add('');
    _steps.add(CmdStep(
      index: index,
      label: cmd.name.trim(),
      sendHex: sendHex,
      replyHex: '',
      ok: false,
    ));
    _log('📨 下发第 ${index + 1} 条: $sendHex');

    final sent = await _writeBytes(bytes);
    if (!sent) {
      _failReason = '第 ${index + 1} 条：写入特征失败（设备可能已断开）';
      _steps[index] = CmdStep(
        index: index,
        label: cmd.name.trim(),
        sendHex: sendHex,
        replyHex: '',
        ok: false,
        note: '写入失败',
      );
      return false;
    }
    if (!cmd.needReply) {
      // 没勾校验也要把设备的真实回包记下来：发完等一小段收包窗口再收手
      final replyHex = await _collectReply(cmd);
      _replies[index] = replyHex;
      _steps[index] = CmdStep(
        index: index,
        label: cmd.name.trim(),
        sendHex: sendHex,
        replyHex: replyHex,
        ok: true,
        note: replyHex.isEmpty ? '未校验·无回包' : '未校验',
      );
      _log('📥 第 ${index + 1} 条设备回包（未校验，仅记录）: '
          '${replyHex.isEmpty ? '无' : replyHex}');
      return true;
    }

    final completer = Completer<bool>();
    _waiter = _ReplyWaiter(
      completer: completer,
      failNeedle: cmd.failNeedle,
      successNeedle: cmd.successNeedle,
      stepText: '第 ${index + 1} 条',
    );
    try {
      final ok = await completer.future.timeout(
        Duration(milliseconds: cmd.timeoutMs),
        onTimeout: () => false,
      );
      final replyHex = spacedHex(_rxBuffer);
      _replies[index] = replyHex;
      if (!ok) {
        _failReason ??= '第 ${index + 1} 条：${cmd.timeoutMs}ms 内没有收到匹配的回包'
            '${_rxBuffer.isEmpty ? '' : '（收到 $replyHex）'}';
      }
      _steps[index] = CmdStep(
        index: index,
        label: cmd.name.trim(),
        sendHex: sendHex,
        replyHex: replyHex,
        ok: ok,
        note: ok
            ? ''
            : (_rxBuffer.isEmpty ? '超时无回包' : '回包不匹配'),
      );
      return ok;
    } finally {
      _waiter = null;
    }
  }

  /// 不校验回包时，也开一段「收包窗口」把设备真实回复收下来。
  ///
  /// - 上限 = 该指令的「超时时间」（钳在 80~800ms，避免拖慢整条队列）；
  /// - 一旦收到数据，再等 80ms 静默就收尾（避免把分帧数据截断）；
  /// - 没订阅通知 / 设备不回包 → 返回空串，本条仍算通过（因为本来就没勾校验）。
  Future<String> _collectReply(SendCommand cmd) async {
    if (_notifySub == null) return '';
    final cap = cmd.timeoutMs < 80
        ? 80
        : (cmd.timeoutMs > 800 ? 800 : cmd.timeoutMs);
    final done = Completer<void>();
    Timer? quiet;

    void arm(int ms) {
      quiet?.cancel();
      quiet = Timer(Duration(milliseconds: ms), () {
        if (!done.isCompleted) done.complete();
      });
    }

    _rxHook = () => arm(80);
    if (_rxBuffer.isNotEmpty) arm(80);
    final hard = Timer(Duration(milliseconds: cap), () {
      if (!done.isCompleted) done.complete();
    });

    try {
      await done.future;
    } finally {
      hard.cancel();
      quiet?.cancel();
      _rxHook = null;
    }
    return spacedHex(_rxBuffer);
  }

  Future<bool> _writeBytes(List<int> bytes) async {
    final ch = _writeChar;
    if (ch == null) return false;
    try {
      await ch.write(bytes, withoutResponse: false);
      return true;
    } catch (e) {
      A4Log.detail('带响应写入失败，降级为无响应写入: $e');
      try {
        await ch.write(bytes, withoutResponse: true);
        return true;
      } catch (e2) {
        _log('无响应写入也失败: $e2');
        return false;
      }
    }
  }

  // -------------------- 收尾 --------------------

  SendResult _cancelled() =>
      SendResult(success: false, errorMessage: '已取消', durationMs: _sw?.elapsedMilliseconds ?? 0);

  /// 统一收尾：取消监听、断开连接、返回结果（只生效一次）。
  SendResult _finish(SendResult result) {
    _overallTimer?.cancel();
    _overallTimer = null;
    _waiter = null;
    _rxHook = null;

    _notifySub?.cancel();
    _notifySub = null;
    _scanSub?.cancel();
    _scanSub = null;
    _connSub?.cancel();
    _connSub = null;

    final ch = _notifyChar;
    if (ch != null) {
      _silently(ch.setNotifyValue(false));
    }
    _notifyChar = null;
    _writeChar = null;

    final dev = _device;
    if (dev != null) {
      _silently(dev.disconnect());
    }
    _device = null;

    final merged = SendResult(
      success: result.success,
      errorMessage: result.errorMessage,
      durationMs: result.durationMs,
      mac: result.mac.isEmpty ? _mac : result.mac,
      sentCount: result.sentCount,
      totalCount: result.totalCount,
      replies: result.replies.isEmpty ? List<String>.from(_replies) : result.replies,
      steps: result.steps.isEmpty ? List<CmdStep>.from(_steps) : result.steps,
    );

    if (_completer != null && !_completer!.isCompleted) {
      _completer!.complete(merged);
    }
    _notify(SendStage.done, merged.sentCount, merged.totalCount);
    return merged;
  }

  void _notify(SendStage stage, int sent, int total) {
    _listener?.call(stage, sent, total);
  }

  /// 收尾时「发了就不管」的异步动作（断开连接 / 取消订阅）：
  /// 失败只记细节日志，不影响本台结果，也不抛未捕获异常。
  void _silently(Future<void> future) {
    unawaited(future.then((_) {}, onError: (Object e) {
      A4Log.detail('收尾动作异常（忽略）: $e');
    }));
  }
}

/// 正在等待某条指令回包的上下文。
class _ReplyWaiter {
  _ReplyWaiter({
    required this.completer,
    required this.failNeedle,
    required this.successNeedle,
    required this.stepText,
  });

  final Completer<bool> completer;
  final String? failNeedle;
  final String? successNeedle;
  final String stepText;
}

// ═══════════════════════════════════════════════════════════════════
// UUID / MAC 归一化
// ═══════════════════════════════════════════════════════════════════

/// 把 UUID 归一化成 128 位小写形式，便于把「16 位短码」和「完整 UUID」当同一个。
///
/// - `FFF0` → `0000fff0-0000-1000-8000-00805f9b34fb`
/// - `0000FFF0-0000-1000-8000-00805F9B34FB` → 小写形式
/// - 认不出的原样返回（小写去空白），保证比较不崩。
String normUuid(String raw) {
  var s = raw.trim().toLowerCase();
  if (s.isEmpty) return '';
  s = s.replaceAll(RegExp(r'[^0-9a-f]'), '');
  if (s.length == 4) {
    return '0000$s-0000-1000-8000-00805f9b34fb';
  }
  if (s.length == 8) {
    return '$s-0000-1000-8000-00805f9b34fb';
  }
  if (s.length == 32) {
    return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}'
        '-${s.substring(16, 20)}-${s.substring(20)}';
  }
  return raw.trim().toLowerCase();
}

/// MAC 归一化：`aabbccddeeff` / `AA-BB-CC-DD-EE-FF` → `AA:BB:CC:DD:EE:FF`。
String normalizeMac(String raw) {
  var s = raw.trim().toUpperCase().replaceAll('-', ':');
  final plain = s.replaceAll(RegExp(r'[^0-9A-F]'), '');
  if (!s.contains(':') && plain.length == 12) {
    final parts = <String>[];
    for (var i = 0; i < 12; i += 2) {
      parts.add(plain.substring(i, i + 2));
    }
    s = parts.join(':');
  }
  return s;
}

/// 判断一段输入是否像 MAC 地址（通用系列的输入可能是 MAC）。
bool looksLikeMac(String raw) {
  final plain = raw.trim().replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
  if (plain.length != 12) return false;
  return RegExp(r'^[0-9A-Fa-f]{12}$').hasMatch(plain);
}
