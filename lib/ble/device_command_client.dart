import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../util/a4_log.dart';
import 'device_info.dart';

/// 统一中文日志（阶段级：始终输出，带 [A4STAGE] 前缀方便过滤）。
void _log(String msg) {
  A4Log.stage(msg);
}

/// Nordic UART Service（NUS）指令客户端。
///
/// 设备侧暴露的透明串口服务：
/// - Service UUID: 6e400001-b5a3-f393-e0a9-e50e24dcca9e
/// - RX（App→设备 写入）: 6e400002-b5a3-f393-e0a9-e50e24dcca9e
/// - TX（设备→App 通知）: 6e400003-b5a3-f393-e0a9-e50e24dcca9e
///
/// 产线用途：OTA 成功且设备重启回连后，下发「马达持续震动」指令；
/// 设备回复同样内容即确认成功，产线以"震不震动"肉眼区分成功/失败设备。
class DeviceCommandClient {
  DeviceCommandClient._();

  static Guid get serviceUuid =>
      Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');
  static Guid get rxWriteUuid => Guid('6e400002-b5a3-f393-e0a9-e50e24dcca9e');
  static Guid get txNotifyUuid => Guid('6e400003-b5a3-f393-e0a9-e50e24dcca9e');

  /// OTA 通过 → 马达持续震动指令（设备会回复相同内容）。
  static List<int> get motorVibrateCommand =>
      [0xFF, 0x55, 0xAA, 0x02, 0x90, 0x01, 0x00];

  /// 下发指令并等待设备回包（回包内容与指令一致才算成功）。
  ///
  /// 前置条件：设备已连接且已完成 discoverServices。
  /// 返回 true = 已收到一致的回包；false = 服务缺失/写入失败/回包超时不一致。
  static Future<bool> sendCommandAwaitEcho(
    BluetoothDevice device,
    List<int> command, {
    Duration replyTimeout = const Duration(seconds: 5),
  }) async {
    final cmdHex = command
        .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join(' ');
    _log('准备下发指令: $cmdHex');

    // 1. 定位服务与特征
    BluetoothCharacteristic? rx;
    BluetoothCharacteristic? tx;
    try {
      for (final s in device.servicesList) {
        if (s.uuid != serviceUuid) continue;
        for (final c in s.characteristics) {
          if (c.uuid == rxWriteUuid) rx = c;
          if (c.uuid == txNotifyUuid) tx = c;
        }
      }
    } catch (e) {
      _log('遍历服务异常: $e');
    }
    if (rx == null || tx == null) {
      _log('⚠️ 未找到 NUS 服务/特征（rx=$rx, tx=$tx），无法下发指令');
      return false;
    }

    // 2. 订阅 TX 通知（与 telink_ota_handler 同款写法：setNotifyValue + onValueReceived；
    //    onValueReceived 是 BehaviorSubject，订阅会重放最后一条，不会漏收即时回包）
    final echo = Completer<List<int>>();
    StreamSubscription<List<int>>? notifySub;
    try {
      await tx.setNotifyValue(true);
      notifySub = tx.onValueReceived.listen((value) {
        if (!echo.isCompleted) echo.complete(List<int>.from(value));
      });
    } catch (e) {
      _log('订阅 TX 通知失败: $e');
      await notifySub?.cancel();
      return false;
    }

    // 3. 写入指令（优先带响应写，失败降级为无响应写）
    bool sent = false;
    try {
      await rx.write(command, withoutResponse: false);
      sent = true;
      _log('指令已写入（带响应）');
    } catch (e) {
      _log('带响应写入失败，降级为无响应写入: $e');
      try {
        await rx.write(command, withoutResponse: true);
        sent = true;
        _log('指令已写入（无响应）');
      } catch (e2) {
        _log('无响应写入也失败: $e2');
      }
    }

    if (!sent) {
      await notifySub.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
      return false;
    }

    // 4. 等待回包并比对
    bool matched = false;
    try {
      final reply = await echo.future.timeout(replyTimeout);
      final replyHex = reply
          .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(' ');
      matched = _bytesEqual(reply, command);
      if (matched) {
        _log('✅ 收到设备回包且内容一致: $replyHex');
      } else {
        _log('⚠️ 收到回包但内容不一致: $replyHex');
      }
    } on TimeoutException {
      _log('⚠️ ${replyTimeout.inSeconds}秒内未收到设备回包');
    } finally {
      await notifySub?.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
    }
    return matched;
  }

  /// 便捷方法：下发马达震动指令并等待确认回包。
  static Future<bool> sendMotorVibrateCommand(BluetoothDevice device) =>
      sendCommandAwaitEcho(device, motorVibrateCommand);

  // ═══════════════════════════════════════════════════════════════════
  // C3 工牌马达指令（正确协议，2026-12 固件确认）
  // ═══════════════════════════════════════════════════════════════════

  /// C3 工牌：马达持续震动指令（**正确**指令）。
  ///
  /// 下发后设备开始持续震动，随后回状态帧；
  /// 不是 A4/T11 那种「原样回显」的错误指令。
  static List<int> get c3MotorVibrateCommand =>
      [0xFF, 0x55, 0xAA, 0x01, 0x90, 0x01];

  /// C3 工牌：期望收到的回包（11 字节）。
  ///
  /// 前半 `FF 55 AA 01 90 00` 是指令回执，后半 `FF 55 AA 00 2F` 是状态帧，
  /// 完整出现才算本台成功。
  static List<int> get c3MotorVibrateReply => [
        0xFF, 0x55, 0xAA, 0x01, 0x90, 0x00,
        0xFF, 0x55, 0xAA, 0x00, 0x2F,
      ];

  /// 便捷方法：C3 工牌下发马达震动指令，等待指定的状态帧回包。
  static Future<bool> sendC3MotorVibrateCommand(BluetoothDevice device) =>
      sendCommandAwaitReply(
        device,
        c3MotorVibrateCommand,
        c3MotorVibrateReply,
      );

  /// 下发指令，等待设备回一帧**指定内容**（不是原样回显）。
  ///
  /// 通知可能分包到达：内部累积字节流，只要出现完整的 [expectedReply]
  /// 连续子序列即算成功。
  ///
  /// 订阅瞬间 onValueReceived（BehaviorSubject）会重放上一条旧值，
  /// 所以先排空 60ms 再下发指令，避免拿旧帧误判成功。
  static Future<bool> sendCommandAwaitReply(
    BluetoothDevice device,
    List<int> command,
    List<int> expectedReply, {
    Duration replyTimeout = const Duration(seconds: 5),
  }) async {
    final chars = _locateNusChars(device);
    if (chars == null) {
      _log('⚠️ 未找到 NUS 服务/特征，无法下发指令');
      return false;
    }
    final (rx, tx) = chars;

    final buffer = <int>[];
    var ready = false;
    var matched = false;
    final completer = Completer<bool>();
    StreamSubscription<List<int>>? sub;

    try {
      await tx.setNotifyValue(true);
      sub = tx.onValueReceived.listen((value) {
        if (!ready || completer.isCompleted) return;
        buffer.addAll(value);
        if (_containsSequence(buffer, expectedReply)) {
          matched = true;
          completer.complete(true);
        }
      });
      await Future<void>.delayed(const Duration(milliseconds: 60));
      buffer.clear();
      ready = true;
    } catch (e) {
      _log('订阅 TX 通知失败: $e');
      await sub?.cancel();
      return false;
    }

    _log('准备下发指令: ${_hex(command)}（期望回包: ${_hex(expectedReply)}）');

    var sent = false;
    try {
      await rx.write(command, withoutResponse: false);
      sent = true;
      _log('指令已写入（带响应）');
    } catch (e) {
      _log('带响应写入失败，降级为无响应写入: $e');
      try {
        await rx.write(command, withoutResponse: true);
        sent = true;
        _log('指令已写入（无响应）');
      } catch (e2) {
        _log('无响应写入也失败: $e2');
      }
    }
    if (!sent) {
      await sub.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
      return false;
    }

    try {
      await completer.future.timeout(replyTimeout);
    } on TimeoutException {
      _log('⚠️ ${replyTimeout.inSeconds}秒内未收到期望回包'
          '（已收 ${buffer.length} 字节: ${_hex(buffer)}）');
    } finally {
      await sub.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
    }

    if (matched) _log('✅ 收到设备期望回包: ${_hex(buffer)}');
    return matched;
  }

  /// [haystack] 中是否包含完整的 [needle] 连续子序列。
  static bool _containsSequence(List<int> haystack, List<int> needle) {
    if (needle.isEmpty || haystack.length < needle.length) return false;
    outer:
    for (var i = 0; i + needle.length <= haystack.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) continue outer;
      }
      return true;
    }
    return false;
  }

  // ═══════════════════════════════════════════════════════════════════
  // 设备信息查询（0x93）—— 闭环中的「查版本号」环节
  // ═══════════════════════════════════════════════════════════════════

  /// 构造查询指令（10 字节）：
  /// `FF 55 AA 05 93 [时间戳 4B 大端] [深度休眠 00]`
  ///
  /// - 时间戳必须是**真实时间**（设备会回显并做 ±2 秒校验），不能填 0；
  /// - 深度休眠位固定 00：填 01 设备回包后会自动关机。
  static List<int> buildQueryInfoCommand({int? unixSeconds}) {
    final ts = unixSeconds ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    return <int>[
      0xFF,
      0x55,
      0xAA,
      0x05,
      DeviceInfoParser.cmdQueryInfo,
      (ts >> 24) & 0xFF,
      (ts >> 16) & 0xFF,
      (ts >> 8) & 0xFF,
      ts & 0xFF,
      0x00, // 深度休眠：必须 00
    ];
  }

  /// 查询设备信息 + 版本号。
  ///
  /// 返回解析结果；失败（服务缺失 / 写失败 / 超时 / 解析失败）返回 null。
  /// 内部默认重试 [attempts] 次（设备刚回连时首包偶发丢失）。
  ///
  /// 说明：下发后**不做任何休眠**，直接等待设备回包；回包是一次性的一大串
  /// 16 进制（87 字节），超出单次 MTU 时会自动累积拼帧。
  static Future<DeviceInfo?> queryDeviceInfo(
    BluetoothDevice device, {
    Duration timeout = const Duration(seconds: 5),
    int attempts = 2,
  }) async {
    final chars = _locateNusChars(device);
    if (chars == null) {
      _log('⚠️ 未找到 NUS 服务/特征，无法查询设备信息');
      return null;
    }

    for (var attempt = 1; attempt <= attempts; attempt++) {
      final info = await _queryInfoOnce(chars.$1, chars.$2, timeout);
      if (info != null) return info;
      if (attempt < attempts) {
        _log('⚠️ 第 $attempt/$attempts 次查询设备信息失败，立即重试');
      }
    }
    _log('❌ 查询设备信息失败（已重试 $attempts 次）');
    return null;
  }

  /// 单次查询：订阅 TX → 下发指令 → 累积到完整帧 → 解析。
  static Future<DeviceInfo?> _queryInfoOnce(
    BluetoothCharacteristic rx,
    BluetoothCharacteristic tx,
    Duration timeout,
  ) async {
    final sentTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cmd = buildQueryInfoCommand(unixSeconds: sentTs);
    _log('🔍 下发设备信息查询指令: ${_hex(cmd)}');

    final completer = Completer<DeviceInfo?>();
    final buffer = <int>[];
    StreamSubscription<List<int>>? sub;

    // onValueReceived 是 BehaviorSubject，订阅瞬间会重放**上一条**回包；
    // 若不丢弃，查询升级后版本时可能读到升级前的旧帧（版本比对直接失效）。
    var ready = false;

    void onData(List<int> value) {
      if (!ready || completer.isCompleted) return;
      buffer.addAll(value);
      final buf = Uint8List.fromList(buffer);
      final start = DeviceInfoParser.findInfoFrameStart(buf);
      if (start < 0) return;

      final total = DeviceInfoParser.frameLengthFromHeader(buf, start);
      final frame = Uint8List.sublistView(buf, start, start + total);
      final result = DeviceInfoParser.parse(frame);
      final info = result.info;
      if (info == null) {
        _log('⚠️ 回包解析失败: ${result.error}；原始: ${_hex(frame)}');
        buffer.clear();
        return;
      }

      // 时间戳校验（仅诊断，不丢弃）：
      // 协议约定设备回显下发时间戳（±2 秒）。实测个别设备时钟未同步会回自己的
      // 时钟，若严格丢弃会直接把"查询"判死，因此这里只提示、不影响解析。
      final devTs = info.deviceTimestamp;
      if (devTs != null) {
        final diff = (devTs - sentTs).abs();
        if (diff > 8) {
          _log('⚠️ 回包时间戳与本机相差 ${diff}s（设备 $devTs / 本机 $sentTs），'
              '可能是设备时钟未同步，不影响本次解析');
        }
      }

      if (!completer.isCompleted) completer.complete(info);
    }

    try {
      await tx.setNotifyValue(true);
      sub = tx.onValueReceived.listen(onData);
      // 丢弃订阅瞬间重放的旧值（不涉及任何业务休眠，仅 60ms 排空）
      await Future<void>.delayed(const Duration(milliseconds: 60));
      buffer.clear();
      ready = true;
    } catch (e) {
      _log('⚠️ 订阅 TX 通知失败: $e');
      await sub?.cancel();
      return null;
    }

    // 写入指令（带响应写失败则降级为无响应写）
    var sent = false;
    try {
      await rx.write(cmd, withoutResponse: false);
      sent = true;
    } catch (e) {
      _log('带响应写入失败，降级为无响应写入: $e');
      try {
        await rx.write(cmd, withoutResponse: true);
        sent = true;
      } catch (e2) {
        _log('无响应写入也失败: $e2');
      }
    }
    if (!sent) {
      await sub.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
      return null;
    }

    try {
      final info = await completer.future.timeout(
        timeout,
        onTimeout: () => null,
      );
      if (info == null) {
        _log('⚠️ ${timeout.inSeconds}秒内未收到设备信息回包（已收 ${buffer.length} 字节）');
        if (buffer.isNotEmpty) {
          _log('   收到的不完整数据: ${_hex(buffer)}');
        }
      }
      return info;
    } finally {
      await sub?.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
    }
  }

  // ═══════════════════════════════════════════════════════════════════
  // 版本号查询（0x17 正确指令）—— C3 / 自营（可切换）使用
  // ═══════════════════════════════════════════════════════════════════

  /// `0x17` 版本查询指令（4 字节）。
  ///
  /// 设备侧拼帧逻辑被 `#if 0` 关掉了，4 字节裸指令可直接受理。
  static List<int> get queryVersion017Command =>
      [0xFF, 0x55, 0xAA, 0x00, 0x17];

  /// 用 `FF 55 AA 00 17` 查询版本号（正确指令）。
  ///
  /// 回包只有版本号（+ 硬编码日期），拿不到 MAC/电量/TF 等；
  /// 解析走 [DeviceInfoParser.parseVersion017] 的宽松规则：
  /// 不信长度字段、允许缺帧尾、按 `vX.Y.Z` 正则取版本。
  ///
  /// 失败（无回包 / 解析不出 X.Y.Z）返回 null，内部自动重试 [attempts] 次。
  static Future<DeviceInfo?> queryVersion017(
    BluetoothDevice device, {
    Duration timeout = const Duration(seconds: 4),
    int attempts = 2,
  }) async {
    final chars = _locateNusChars(device);
    if (chars == null) {
      _log('⚠️ 未找到 NUS 服务/特征，无法查询版本号（0x17）');
      return null;
    }

    for (var attempt = 1; attempt <= attempts; attempt++) {
      final info = await _queryVersion017Once(chars.$1, chars.$2, timeout);
      if (info != null) return info;
      if (attempt < attempts) {
        _log('⚠️ 第 $attempt/$attempts 次 0x17 查询失败，立即重试');
      }
    }
    _log('❌ 0x17 版本查询失败（已重试 $attempts 次）');
    return null;
  }

  /// 单次 0x17 查询：订阅 → 下发 → 累积字节 → 帧尾或静默 120ms 后解析。
  static Future<DeviceInfo?> _queryVersion017Once(
    BluetoothCharacteristic rx,
    BluetoothCharacteristic tx,
    Duration timeout,
  ) async {
    final cmd = queryVersion017Command;
    _log('🔍 下发 0x17 版本查询指令: ${_hex(cmd)}');

    final buffer = <int>[];
    final completer = Completer<DeviceInfo?>();
    StreamSubscription<List<int>>? sub;
    Timer? settle;
    var ready = false;

    void parseAndComplete() {
      if (completer.isCompleted || buffer.isEmpty) return;
      final r = DeviceInfoParser.parseVersion017(buffer);
      if (r.info != null) {
        completer.complete(r.info);
      } else {
        // 解析不出来可能还在分包：不立刻判死，等后续数据或超时兜底
        _log('⚠️ 0x17 回包暂时解析失败: ${r.error}');
      }
    }

    void onData(List<int> value) {
      if (!ready || completer.isCompleted) return;
      buffer.addAll(value);
      settle?.cancel();
      if (DeviceInfoParser.containsVersion017Tail(buffer)) {
        // 已收全帧（帧尾到了），立即解析
        parseAndComplete();
        return;
      }
      // 没有帧尾：静默 120ms 后按已收到的内容宽松解析
      settle = Timer(const Duration(milliseconds: 120), parseAndComplete);
    }

    try {
      await tx.setNotifyValue(true);
      sub = tx.onValueReceived.listen(onData);
      // BehaviorSubject 订阅瞬间会重放上一条旧帧，先排空 60ms
      await Future<void>.delayed(const Duration(milliseconds: 60));
      buffer.clear();
      ready = true;
    } catch (e) {
      _log('⚠️ 订阅 TX 通知失败: $e');
      settle?.cancel();
      await sub?.cancel();
      return null;
    }

    var sent = false;
    try {
      await rx.write(cmd, withoutResponse: false);
      sent = true;
    } catch (e) {
      _log('带响应写入失败，降级为无响应写入: $e');
      try {
        await rx.write(cmd, withoutResponse: true);
        sent = true;
      } catch (e2) {
        _log('无响应写入也失败: $e2');
      }
    }
    if (!sent) {
      settle?.cancel();
      await sub.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
      return null;
    }

    try {
      final r = await completer.future.timeout(timeout, onTimeout: () => null);
      if (r != null) {
        _log('✅ 0x17 版本号: ${r.firmwareVersion}（原始: ${r.rawReplyHex}）');
        return r;
      }
      // 超时：把已经收到的部分再压一次，能提出 X.Y.Z 也算成功（宽松）
      _log('⚠️ ${timeout.inSeconds}秒内未收到 0x17 完整回包'
          '（已收 ${buffer.length} 字节）');
      if (buffer.isNotEmpty) {
        _log('   已收原始数据: ${_hex(buffer)}');
        final parsed = DeviceInfoParser.parseVersion017(buffer);
        if (parsed.info != null) {
          _log('ℹ️ 按已收到的内容解析成功: '
              '${parsed.info!.firmwareVersion}（缺帧尾，已放宽）');
          return parsed.info;
        }
        _log('   ${parsed.error}');
      }
      return null;
    } finally {
      settle?.cancel();
      await sub?.cancel();
      try {
        await tx.setNotifyValue(false);
      } catch (_) {}
    }
  }

  /// 定位 NUS 服务下的读写特征。
  static (BluetoothCharacteristic, BluetoothCharacteristic)? _locateNusChars(
      BluetoothDevice device) {
    BluetoothCharacteristic? rx;
    BluetoothCharacteristic? tx;
    try {
      for (final s in device.servicesList) {
        if (s.uuid != serviceUuid) continue;
        for (final c in s.characteristics) {
          if (c.uuid == rxWriteUuid) rx = c;
          if (c.uuid == txNotifyUuid) tx = c;
        }
      }
    } catch (e) {
      _log('遍历服务异常: $e');
    }
    if (rx == null || tx == null) return null;
    return (rx, tx);
  }

  static String _hex(List<int> bytes) => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// 指令字节辅助（供调试打印）。
extension Uint8ListX on Uint8List {
  String get hexString => map((b) =>
          b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');
}
