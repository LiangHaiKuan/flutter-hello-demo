import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../ota/base/base_ota_callback.dart';
import '../ota/constant/telink_status.dart';
import '../ota/telink/telink_ota_handler.dart';
import '../series/product_series.dart';
import '../util/a4_log.dart';
import 'device_command_client.dart';
import 'device_info.dart';
import 'sn_parser.dart';

/// 内部统一日志（阶段级：中文、低频、始终输出，统一带 [A4STAGE] 前缀方便过滤）。
void _log(String msg) {
  A4Log.stage(msg);
}

/// 单台 OTA 的最终结果。
class OtaResult {
  final bool success;
  final double progress; // 终止时的进度（0~1）
  final String? errorMessage;
  final int durationMs;

  /// 升级前设备上报的版本号（0x93 回包 0x0E 字段）；查询失败为 null。
  final String? versionBefore;

  /// 升级后（重启回连）设备上报的版本号；查询失败为 null。
  final String? versionAfter;

  /// 升级前采集到的完整设备信息。
  final DeviceInfo? infoBefore;

  /// 升级后采集到的完整设备信息。
  final DeviceInfo? infoAfter;

  const OtaResult({
    required this.success,
    this.progress = 0,
    this.errorMessage,
    this.durationMs = 0,
    this.versionBefore,
    this.versionAfter,
    this.infoBefore,
    this.infoAfter,
  });

  factory OtaResult.fail(String message, {int durationMs = 0}) =>
      OtaResult(success: false, errorMessage: message, durationMs: durationMs);

  factory OtaResult.ok({required int durationMs, double progress = 1}) =>
      OtaResult(success: true, progress: progress, durationMs: durationMs);

  /// 复制并补齐采集数据（收尾时统一挂载）。
  OtaResult withInfo({
    String? versionBefore,
    String? versionAfter,
    DeviceInfo? infoBefore,
    DeviceInfo? infoAfter,
  }) =>
      OtaResult(
        success: success,
        progress: progress,
        errorMessage: errorMessage,
        durationMs: durationMs,
        versionBefore: this.versionBefore ?? versionBefore,
        versionAfter: this.versionAfter ?? versionAfter,
        infoBefore: this.infoBefore ?? infoBefore,
        infoAfter: this.infoAfter ?? infoAfter,
      );
}

/// 单台 OTA 流程的阶段，用于 UI 精确展示当前在哪一步。
enum OtaStage {
  idle,
  scanning,
  connecting,
  discoveringServices,

  /// 正在查询设备信息/版本号（0x93 错位指令 或 0x17 正确指令）。
  queryingVersion,
  upgrading,

  /// OTA 传输已完成，等待设备自动重启（约 15 秒后重启并断开蓝牙）。
  waitingReboot,

  /// 设备已重启，正在回连并下发「马达震动」成功指令做最终确认。
  verifying,
  done,
}

/// 单台 OTA 流程的状态回调（阶段切换 + 进度更新）。
typedef OtaProgressListener = void Function(
    OtaStage stage, double progress /* 0~1 */);

/// 单台设备完整 OTA 编排器：扫描 → 连接 → 发现服务 → TeLink OTA 握手传输 → 断开。
///
/// 设计要点：
/// - **严格单实例串行**：同一时刻一个 [OtaRunner] 只服务一台设备，BLE 同时只能连一台。
/// - 协议层完全复用主项目的 [TeLinkOtaHandler]，本类只负责"把设备连上、把 handler 跑起来、
///   把结果收回来"。
/// - 各阶段超时独立，单台失败不影响调用方队列继续下一台。
class OtaRunner implements BaseOtaCallback {
  OtaRunner();

  // ---- 超时配置（集中管理，方便整体调参）----
  static const Duration _scanTimeout = Duration(seconds: 30);
  static const Duration _connectTimeout = Duration(seconds: 15);

  /// OTA 传输完成后，等待设备自动重启断开的最长时间。
  /// 实测设备在收完数据后约 15 秒重启，留 30 秒冗余。
  static const Duration _rebootDisconnectTimeout = Duration(seconds: 30);

  /// 检测到重启断开后，等待设备重启完成再回连的时间。
  static const Duration _rebootSettleDelay = Duration(seconds: 2);

  /// 回连重试次数（设备重启后广播恢复有快有慢）。
  static const int _reconnectAttempts = 3;

  /// 版本查询重试次数（0x93 指令偶发丢包）。
  static const int _infoQueryAttempts = 2;

  /// 升级后（刚重启回连）查询重试次数——设备刚起来，服务链路可能还没完全就绪，
  /// 给稍多一点重试，避免误判"版本查询失败"。
  static const int _infoQueryAttemptsAfter = 3;

  /// 单台 OTA 整体兜底超时（扫描 + 连接 + 传输 + 重启回连验证全程）。
  /// 公开供 UI 展示同口径的剩余倒计时。
  /// 原 5 分钟 + 重启回连验证段（约 30~90 秒）→ 调整为 6 分钟。
  static const Duration otaOverallTimeout = Duration(minutes: 6);
  static const int _requestMtu = 512;

  BluetoothDevice? _device;
  TeLinkOtaHandler? _handler;

  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;

  Completer<OtaResult>? _completer;
  Timer? _overallTimer;
  Stopwatch? _sw;

  /// 后验证流程是否已启动（防止 onSuccess 重复触发导致流程重入）。
  bool _postVerifyStarted = false;

  /// 升级前 / 升级后采集到的设备信息与版本号（0x93 查询）。
  DeviceInfo? _infoBefore;
  DeviceInfo? _infoAfter;
  String? _versionBefore;
  String? _versionAfter;

  /// 上次输出进度日志的百分比（每 10% 才打一条，避免刷屏）。
  int _lastLoggedProgress = -10;

  /// 收尾时发起的断开连接 Future（异步，成功后可由队列等待，确保连接完全释放）。
  Future<void>? _disconnectFuture;

  OtaProgressListener? _listener;
  bool _aborted = false;

  /// 本次目标是否按蓝牙名称匹配（false = 按 SN 匹配）。
  bool _matchByName = false;

  /// 本次收尾是否保留连接不主动断开（特殊设备）。
  bool _keepConnection = false;

  /// 马达震动指令协议（随系列走，见 [MotorFeedbackMode]）。
  ///
  /// - legacyEcho：产测遗留的错误指令，原样回显即成功（A4 / T11 等）；
  /// - c3VibrateAck：C3 正确指令，收到状态帧才成功。
  MotorFeedbackMode _motorFeedback = MotorFeedbackMode.legacyEcho;

  /// 版本号查询用哪条指令（④「使用错位 0x93 指令」开关）。
  ///
  /// - true ：0x93 错位指令，回复内容多（MAC / SN / 电量 / TF / 版本 ...）；
  /// - false：`FF 55 AA 00 17` 正确指令，只回版本号，其它字段记录留空。
  bool _useInfo93 = true;

  /// 是否做「升级前后版本对比」（首页「升级配置」里的复选框，默认开）。
  ///
  /// - true ：升级后版本 ≠ 升级前版本才算成功，比对通过才下发震动指令；
  /// - false：不比对版本（照样查询并写入记录表），回连成功后**立即**下发
  ///   震动指令，设备持续震动即视为完成。
  bool _compareVersion = true;

  /// 纯测试模式（升级配置里的「纯测试模式」，默认关）。
  ///
  /// 只确认 bin 完整下发到设备：传输完成即判成功，不等重启、不回连、
  /// 不比对版本、不发「震动」指令。产线只用于验证固件包本身。
  bool _testMode = false;

  /// 整体超时是否已触发：超时（>5min）的设备视为异常，
  /// 即使 keepConnection 也强制断开清理连接态，避免残留占用。
  bool _timedOut = false;

  /// 对一台设备执行完整 OTA。
  ///
  /// [sn] 目标标识，按以下优先级解析定位方式：
  /// - [mac] 非空：特殊设备批量模式，预扫描已拿到 MAC，直接连接（跳过 BLE 扫描）；
  /// - [matchByName]：按蓝牙设备名称匹配（忽略大小写），用于单台特殊设备；
  /// - 默认：按 SN 匹配（广播 manufacturerData 解析出的 SN 精确比对）。
  /// [keepConnection] 为 true 时（特殊设备），收尾**不主动断开连接**——
  /// 直接进行下一台升级；连接生命周期完全由设备控制（OTA 完成后设备自行断开）。
  /// [compareVersion] 为 false 时跳过版本比对（版本号仍会查询并记录到数据表），
  /// 回连成功后立即下发震动指令。
  /// [firmware] 已加载到内存的固件；[listener] 阶段/进度回调。
  /// 返回最终结果（成功/失败 + 原因 + 耗时）。永远会 resolve（不抛异常），便于上层队列串联。
  Future<OtaResult> runForSn({
    required String sn,
    required ByteData firmware,
    OtaProgressListener? listener,
    bool matchByName = false,
    String? mac,
    bool keepConnection = false,
    bool compareVersion = true,
    bool testMode = false,
    MotorFeedbackMode motorFeedback = MotorFeedbackMode.legacyEcho,
    bool useInfo93 = true,
  }) async {
    final sw = Stopwatch()..start();
    _sw = sw;
    _listener = listener;
    _aborted = false;
    _matchByName = matchByName;
    _keepConnection = keepConnection;
    _compareVersion = compareVersion;
    _testMode = testMode;
    _motorFeedback = motorFeedback;
    _useInfo93 = useInfo93;
    _timedOut = false;
    _postVerifyStarted = false;
    _infoBefore = null;
    _infoAfter = null;
    _versionBefore = null;
    _versionAfter = null;
    _lastLoggedProgress = -10;
    _completer = Completer<OtaResult>();

    if (_testMode) {
      _log('⚠️ 纯测试模式：只验证 bin 是否完整下发到设备；'
          '不等重启、不回连、不比对版本、不发震动指令');
    }

    // 整体兜底超时
    _overallTimer?.cancel();
    _overallTimer = Timer(otaOverallTimeout, () {
      if (!_completer!.isCompleted) {
        _timedOut = true;
        _finish(OtaResult.fail('OTA 整体超时（${otaOverallTimeout.inMinutes}min）',
            durationMs: sw.elapsedMilliseconds));
      }
    });

    try {
      // 1. 定位目标设备，拿到 MAC（remoteId）
      _notifyStage(OtaStage.scanning);
      String? remoteId;
      if (mac != null) {
        // 特殊设备批量：预扫描已拿到 MAC，直接连接（跳过 BLE 扫描）
        _log('目标已由预扫描定位: MAC=$mac, name=$sn');
        remoteId = mac;
      } else {
        remoteId = await _scanForSn(sn);
      }
      if (_aborted) return _cancelledResult(sw);
      if (remoteId == null) {
        final targetDesc =
            _matchByName ? '名称为「$sn」的设备' : 'SN=$sn 的设备';
        return _finish(OtaResult.fail('扫描超时，未发现 $targetDesc',
            durationMs: sw.elapsedMilliseconds));
      }

      // 【对齐原项目】用 fromId 构造全新的 BluetoothDevice，不复用扫描结果对象，
      // 避免扫描结果 device 的内部状态（如残留连接）污染本次连接。
      final device = BluetoothDevice.fromId(remoteId);
      _device = device;

      // 2. 连接
      _notifyStage(OtaStage.connecting);
      _log('开始连接设备: MAC=$remoteId, target SN=$sn');
      final connected = await _connect(device);
      if (_aborted) return _cancelledResult(sw);
      if (!connected) {
        return _finish(OtaResult.fail('BLE 连接失败/超时',
            durationMs: sw.elapsedMilliseconds));
      }
      _log('✅ 已连接: MAC=$remoteId');

      // 3. 发现服务（handler 构造依赖 servicesList）
      _notifyStage(OtaStage.discoveringServices);
      try {
        _log('开始发现服务...');
        await device.discoverServices();
        _log('发现服务完成，共 ${device.servicesList.length} 个服务');
        for (final s in device.servicesList) {
          _log('  服务: ${s.uuid}');
        }
      } catch (e, st) {
        _log('发现服务异常: $e\n$st');
        return _finish(OtaResult.fail('发现服务失败: $e',
            durationMs: sw.elapsedMilliseconds));
      }

      if (_aborted) return _cancelledResult(sw);

      // 4. 升级前查询设备信息 / 版本号（0x93 错位指令 或 0x17 正确指令）
      //    作用：① 记录升级前版本，供升级后做版本比对（闭环判据）；
      //         ② 采集 MAC / SN / 电量 / TF / RSSI 等产线数据（仅 0x93 有）。
      //    查询失败不阻断升级（继续 OTA），但最终会因「无法比对版本」判失败。
      //    特殊设备（keepConnection，如 R4-7/WeCom Note）没有 NUS 指令通道，
      //    直接跳过，避免白白等待 2×5 秒超时。
      //    纯测试模式也不查版本（模式本身不看版本，省时间）。
      if (!_keepConnection && !_testMode) {
        _notifyStage(OtaStage.queryingVersion);
        _log('🔍 升级前查询设备信息与版本号...');
        final before = await _queryInfo(
          device,
          attempts: _infoQueryAttempts,
        );
        if (before != null) {
          _infoBefore = before;
          _versionBefore = before.firmwareVersion;
          _log('📋 升级前版本号: '
              '${before.firmwareVersion.isEmpty ? '（空）' : before.firmwareVersion}');
          _log('📋 升级前设备信息: ${before.describe()}');
        } else {
          _log('⚠️ 升级前查询设备信息失败（不影响升级继续）。'
              '若为旧固件（如 V1）无版本查询接口，属正常现象；'
              '升级后将以「能查到版本号」确认升级生效');
        }
      }

      if (_aborted) return _cancelledResult(sw);

      // 5. 固件头部预检（诊断用：确认 bin 头部格式是否符合 TeLink Total FW Descriptor）
      _verifyFirmwareHeader(firmware);

      // 6. 构造 handler 并启动 OTA
      _notifyStage(OtaStage.upgrading, 0);
      _log('构造 TeLinkOtaHandler 并启动 OTA');
      _handler = TeLinkOtaHandler(device)
        ..addCallback(this)
        ..init(firmware, ''); // currentVersion 仅用于日志，协议层不校验版本
      _handler!.startOta();
      _log('OTA 已启动，等待协议回调...');

      // 5. 等待回调 resolve（onSuccess/onError/onTimeoutError）
      return await _completer!.future.then((r) => r.withInfo(
            versionBefore: _versionBefore,
            versionAfter: _versionAfter,
            infoBefore: _infoBefore,
            infoAfter: _infoAfter,
          ));
    } catch (e) {
      return _finish(OtaResult.fail('流程异常: $e',
          durationMs: sw.elapsedMilliseconds));
    }
  }

  /// 请求停止当前 BLE 扫描（用于 UI 取消预扫描；忽略异常）。
  static Future<void> cancelScan() async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
  }

  /// 预扫描：收集所有蓝牙名称与 [name] 匹配的设备（忽略大小写），按 MAC 去重，
  /// 最多 [maxCount] 台（收满提前结束），超时 [timeout] 返回已收集的部分。
  ///
  /// 用于特殊设备批量升级：先扫出同名设备清单（名称 + MAC），
  /// 再逐台按 MAC 直连升级，避免升级时反复按名称扫描。
  /// [onFound] 每发现一台回调一次（设备名称 + MAC），供调用方跨轮次累计去重与实时展示。
  /// [cancelSignal] 完成时立即结束本轮扫描（供 UI 手动停止，不必等到超时）。
  ///
  /// 注意：调用方取消时也可直接 [FlutterBluePlus.stopScan]，
  /// 本方法会在超时后自行收尾，不阻塞调用方。
  static Future<List<({String name, String mac})>> scanDevicesByName(
    String name, {
    Duration timeout = const Duration(seconds: 10),
    int maxCount = 5,
    void Function(String name, String mac)? onFound,
    Future<void>? cancelSignal,
  }) async {
    final target = name.trim().toUpperCase();
    final found = <String, String>{}; // mac -> 实际广播名称
    final done = Completer<void>();
    StreamSubscription<List<ScanResult>>? sub;
    Timer? watchdog;

    // 手动取消：立即结束本轮（finally 中统一 stopScan）
    cancelSignal?.then((_) {
      if (!done.isCompleted) done.complete();
    });

    try {
      await FlutterBluePlus.stopScan();

      sub = FlutterBluePlus.onScanResults.listen((results) {
        for (final r in results) {
          final macAddr = r.device.remoteId.str;
          if (found.containsKey(macAddr)) continue;
          if (r.device.platformName.trim().toUpperCase() == target) {
            found[macAddr] = r.device.platformName;
            _log('预扫描发现同名设备: name=${r.device.platformName}, MAC=$macAddr '
                '(${found.length}/$maxCount)');
            onFound?.call(r.device.platformName, macAddr);
            if (found.length >= maxCount && !done.isCompleted) {
              done.complete();
            }
          }
        }
      });

      try {
        await FlutterBluePlus.startScan(
          continuousUpdates: true,
          continuousDivisor: 1,
          androidScanMode: AndroidScanMode.lowLatency,
        );
      } catch (e) {
        _log('预扫描 startScan 失败: $e');
      }

      watchdog = Timer(timeout, () {
        if (!done.isCompleted) done.complete();
      });
      await done.future;
    } finally {
      watchdog?.cancel();
      await sub?.cancel();
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
    }

    _log('预扫描结束: 共发现 ${found.length} 台同名设备「$name」');
    return found.entries
        .map((e) => (name: e.value, mac: e.key))
        .toList();
  }

  // -------------------- 阶段实现 --------------------

  /// 扫描目标 SN，返回设备的 remoteId（MAC）；未命中返回 null。
  /// 固件头部预检：解析 TeLink Total FW Descriptor 头 20 字节，确认格式合法。
  /// 这一步只是诊断，不阻断流程；若 validSize 异常会明确打印，便于定位
  /// 「_sendTotalFwDescriptorNotify null」类问题的根因。
  void _verifyFirmwareHeader(ByteData fw) {
    try {
      final total = fw.lengthInBytes;
      if (total < 20) {
        _log('⚠️ 固件预检失败：bin 仅 $total 字节，< 20，无法解析头部');
        return;
      }
      // 取前 20 字节做小端解析（与 BootOtaPacketParser._parseTotalFwDesc 一致）
      int readUint32LE(int offset) =>
          fw.getUint32(offset, Endian.little);

      final version = readUint32LE(0);
      final validSize = readUint32LE(4);
      final fwCount = readUint32LE(8);
      final totalSize = readUint32LE(12);
      final fwGroupCount = readUint32LE(16);

      _log('固件预检: binTotal=$total B | '
          'version=0x${version.toRadixString(16).padLeft(8, '0').toUpperCase()} '
          'validSize=$validSize fwCount=$fwCount '
          'totalSize=$totalSize(${totalSize.toRadixString(16)}) '
          'fwGroupCount=$fwGroupCount');

      if (validSize > total) {
        _log('⚠️⚠️⚠️ 固件预检异常：validSize($validSize) > binTotal($total)，'
            'parser 将判定为非法固件并返回 null → OTA 必然失败(0x0D timeout)。'
            '请确认这是正确的 TeLink OTA 固件 bin。');
      }
      if (fwCount == 0 || fwCount > 64) {
        _log('⚠️ 固件预检异常：fwCount=$fwCount 不合理（应为 1~几十）');
      }
    } catch (e) {
      _log('固件预检异常（忽略）: $e');
    }
  }

  /// 判定扫描结果是否为目标设备：
  /// - 按名称模式：蓝牙设备名称精确比对（忽略大小写、首尾空白），用于 WeCom Note 等特殊设备
  ///   （其广播 manufacturerData 为信标格式，不含 SN 数据，设备身份即蓝牙名称）；
  /// - 按 SN 模式：广播解析出的 SN 与目标精确比对（原有逻辑）。
  bool _isTargetDevice(ScanResult r, String target) {
    if (_matchByName) {
      return r.device.platformName.trim().toUpperCase() ==
          target.trim().toUpperCase();
    }
    return SnParser.fromScanResult(r) == target;
  }

  Future<String?> _scanForSn(String sn) async {
    final found = Completer<String?>();
    Timer? watchdog;

    // 先彻底清理上一次的监听，避免累积结果污染本次匹配
    await FlutterBluePlus.stopScan();
    _scanSub?.cancel();
    _scanSub = null;

    _scanSub = FlutterBluePlus.onScanResults.listen((results) {
      if (found.isCompleted) return; // 已命中/超时，忽略后续结果
      for (final r in results) {
        if (_isTargetDevice(r, sn)) {
          _log('✅ 命中目标设备 target=$sn '
              '(MAC=${r.device.remoteId}, name=${r.device.platformName}, '
              'byName=$_matchByName)');
          found.complete(r.device.remoteId.str);
          return;
        }
        final parsedSn = SnParser.fromScanResult(r);
        if (parsedSn.isNotEmpty) {
          _log('扫描发现设备: name=${r.device.platformName}, parsedSN=$parsedSn, target=$sn');
        }
      }
    });

    try {
      _log('开始扫描 SN=$sn，超时 ${_scanTimeout.inSeconds}s');
      await FlutterBluePlus.startScan(
        continuousUpdates: true,
        continuousDivisor: 1,
        androidScanMode: AndroidScanMode.lowLatency,
      );
    } catch (e) {
      _log('startScan 失败: $e');
    }

    watchdog = Timer(_scanTimeout, () {
      if (!found.isCompleted) {
        _log('扫描超时（${_scanTimeout.inSeconds}s）未发现 SN=$sn');
        found.complete(null);
      }
    });

    final result = await found.future;
    watchdog.cancel();
    // 立即停止扫描并取消监听，杜绝残留结果影响后续流程
    _scanSub?.cancel();
    _scanSub = null;
    await FlutterBluePlus.stopScan();
    _log('扫描结束，结果: ${result != null ? "命中 $result" : "未发现"}');
    return result;
  }

  Future<bool> _connect(BluetoothDevice device) async {
    final done = Completer<bool>();

    _connSub?.cancel();

    // 【对齐原项目】connectionState 是 BehaviorSubject，订阅瞬间会立即推送当前状态。
    // 若设备此前残留 disconnected 状态（例如 FBP 内部重连/断开），会立刻收到 disconnected，
    // 导致误判为连接失败。跳过订阅后的第一个 disconnected 事件。
    bool isFirstEvent = true;

    _connSub = device.connectionState.listen((state) {
      // 跳过订阅瞬间发送的初始 disconnected 状态
      if (isFirstEvent &&
          state == BluetoothConnectionState.disconnected &&
          !done.isCompleted) {
        isFirstEvent = false;
        _log('跳过初始 disconnected 状态，等待真正连接结果');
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

    // 给连接状态一个收敛窗口（某些设备 connect 返回早于状态回调）
    final connected = await done.future
        .timeout(const Duration(seconds: 3), onTimeout: () => device.isConnected);

    // 连接成功后立即取消本监听，避免后续 OTA 期间的断开被误判。
    _connSub?.cancel();
    _connSub = null;

    if (connected) {
      // 【对齐原项目】连接成功后立刻做三项参数优化，提升 OTA 传输稳定性与速度。
      try {
        await device.requestMtu(_requestMtu, predelay: 0.0001);
        await device.requestConnectionPriority(
            connectionPriorityRequest: ConnectionPriority.high);
        await device.setPreferredPhy(
            txPhy: Phy.le2m.mask,
            rxPhy: Phy.le2m.mask,
            option: PhyCoding.noPreferred);
        _log('连接参数优化完成: mtu=${device.mtuNow}');
      } catch (e) {
        _log('连接参数优化失败（忽略）: $e');
      }
    }

    return connected;
  }

  // -------------------- BaseOtaCallback 实现 --------------------

  @override
  void onProgress(int sentCount, int totalCount, double progress) {
    // TeLink handler 传入的 progress 已经是 0~1 的比例
    _notifyStage(OtaStage.upgrading, progress);

    // 每提升 10% 才打一条中文阶段日志（逐包打会刷爆窗口），产线可据此判断进度
    final pct = (progress * 100).floor();
    if (pct >= _lastLoggedProgress + 10) {
      _lastLoggedProgress = pct;
      _log('📶 升级进度 $pct%（已发 $sentCount/$totalCount 包）');
    }
  }

  @override
  void onSuccess() {
    _notifyStage(OtaStage.upgrading, 1);
    _log('🎉 OTA 数据全部发送完成，协议层报告成功');

    // 特殊设备（keepConnection）：保持原行为——不主动断开、不回连验证，
    // 直接判定成功，连接生命周期由设备控制。
    //
    // 纯测试模式（_testMode）：只确认 bin 已完整下发，同样就此收尾，
    // 不等重启、不回连、不比对、不发震动指令。
    if (_keepConnection || _testMode) {
      if (!_completer!.isCompleted) {
        if (_testMode) {
          _log('✅ 纯测试模式：bin 已完整下发，本台按「下发完成」判定结束');
        }
        _finish(OtaResult(success: true, progress: 1,
            durationMs: _sw?.elapsedMilliseconds ?? 0));
      }
      return;
    }

    // 普通设备：传输成功 ≠ 任务完成。
    // 设备约 15 秒后自动重启并断开蓝牙，重启完成后回连并下发
    // 「马达持续震动」指令；收到一致的回包，这一台才算彻底完成。
    if (_postVerifyStarted) return;
    _postVerifyStarted = true;
    unawaited(_runPostOtaVerify());
  }

  /// OTA 传输成功后的后验证流程：
  /// 等重启断开 → 等 2 秒重启完成 → 回连（最多 3 次）→ 下发马达指令并等回包。
  /// 全程任一步失败都会以失败收尾，并输出中文日志方便产线定位。
  Future<void> _runPostOtaVerify() async {
    final sw = _sw ?? (Stopwatch()..start());

    // ---- 第 1 步：等待设备重启导致的断开（区分"传输中断开"靠协议层，
    //      走不到这里；能进这里说明数据已全部收完）----
    _notifyStage(OtaStage.waitingReboot);
    _log('⏳ 等待设备自动重启（预计约15秒，最长等 ${_rebootDisconnectTimeout.inSeconds} 秒）...');
    final sawDisconnect = await _waitForDeviceDisconnect(_rebootDisconnectTimeout);
    if (_aborted) {
      _finish(OtaResult(success: false, errorMessage: '已取消',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    if (!sawDisconnect) {
      _log('❌ ${_rebootDisconnectTimeout.inSeconds}秒内未检测到设备重启断开');
      _finish(OtaResult.fail(
          '升级后未检测到设备重启（${_rebootDisconnectTimeout.inSeconds}s），无法确认升级成功',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    _log('✅ 检测到设备重启断开（升级型重启），等待重启完成 $_rebootSettleDelay 秒...');
    await Future.delayed(_rebootSettleDelay);
    if (_aborted) {
      _finish(OtaResult(success: false, errorMessage: '已取消',
          durationMs: sw.elapsedMilliseconds));
      return;
    }

    // ---- 第 2 步：回连设备（最多重试 3 次）----
    _notifyStage(OtaStage.verifying);
    final remoteId = _device?.remoteId.str;
    if (remoteId == null) {
      _finish(OtaResult.fail('回连失败：丢失设备 MAC 地址',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    BluetoothDevice? reconnected;
    for (var attempt = 1; attempt <= _reconnectAttempts; attempt++) {
      _log('🔗 第 $attempt/$_reconnectAttempts 次回连: MAC=$remoteId');
      final dev = BluetoothDevice.fromId(remoteId);
      final ok = await _connect(dev);
      if (_aborted) {
        _finish(OtaResult(success: false, errorMessage: '已取消',
            durationMs: sw.elapsedMilliseconds));
        return;
      }
      if (ok) {
        reconnected = dev;
        _log('✅ 回连成功');
        break;
      }
      _log('⚠️ 第 $attempt 次回连失败${attempt < _reconnectAttempts ? '，2秒后重试' : ''}');
      if (attempt < _reconnectAttempts) {
        await Future.delayed(const Duration(seconds: 2));
      }
    }
    if (reconnected == null) {
      _finish(OtaResult.fail('升级后回连失败（已重试 $_reconnectAttempts 次），'
          '设备可能未重启完成或广播未恢复',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    _device = reconnected;

    // ---- 第 3 步：重新发现服务 ----
    _notifyStage(OtaStage.discoveringServices);
    try {
      _log('回连后开始发现服务...');
      await reconnected.discoverServices();
      _log('发现服务完成，共 ${reconnected.servicesList.length} 个服务');
    } catch (e) {
      _log('回连后发现服务异常: $e');
      _finish(OtaResult.fail('回连后发现服务失败: $e',
          durationMs: sw.elapsedMilliseconds));
      return;
    }

    // ---- 第 4 步：按「前后版本对比」配置分流 ----
    //    A. 开启对比（默认）：查升级后版本 → 比对 → 通过才下发震动指令；
    //    B. 关闭对比：回连成功后立即下发震动指令，版本号仍查询并记录。
    if (_compareVersion) {
      await _finishWithVersionCheck(reconnected);
    } else {
      await _finishWithoutVersionCheck(reconnected);
    }
  }

  /// 当前查询指令的简称（日志 / 失败原因里用）。
  String get _queryCmdLabel => _useInfo93 ? '0x93' : '0x17';

  /// 按 ④「使用错位 0x93 指令」配置查询设备信息 / 版本号。
  ///
  /// - 勾选（自营系列默认）：`0x93` 错位指令，回复内容多；
  /// - 不勾（C3 工牌默认）：`FF 55 AA 00 17` 正确指令，只回版本号。
  Future<DeviceInfo?> _queryInfo(BluetoothDevice dev,
      {required int attempts}) {
    if (_useInfo93) {
      _log('🔍 使用 0x93 指令查询（错位指令，回复内容多）');
      return DeviceCommandClient.queryDeviceInfo(dev, attempts: attempts);
    }
    _log('🔍 使用 0x17 正确指令查询版本号（FF 55 AA 00 17，'
        '只能拿到版本号，其它设备信息留空）');
    return DeviceCommandClient.queryVersion017(dev, attempts: attempts);
  }

  /// 按系列协议下发「马达持续震动」指令并等待确认回包。
  ///
  /// - legacyEcho（A4 / T11 等）：产测遗留指令 `FF 55 AA 02 90 01 00`，
  ///   设备原样回传同一串才算成功（出错也照用，错将错就错）；
  /// - c3VibrateAck（C3 工牌）：正确指令 `FF 55 AA 01 90 01`，
  ///   设备震动后回 `FF 55 AA 01 90 00 FF 55 AA 00 2F` 才算成功。
  Future<bool> _sendMotorCommand(BluetoothDevice dev) {
    if (_motorFeedback == MotorFeedbackMode.c3VibrateAck) {
      _log('📨 使用 C3 正确马达指令：FF 55 AA 01 90 01 '
          '（期望回包 FF 55 AA 01 90 00 FF 55 AA 00 2F）');
      return DeviceCommandClient.sendC3MotorVibrateCommand(dev);
    }
    return DeviceCommandClient.sendMotorVibrateCommand(dev);
  }

  /// 模式 A（默认）：升级后再次查询版本号，与升级前比对。
  ///
  /// 判据（按产线要求）：升级前版本 ≠ 升级后版本，才算升级成功。
  /// 比对通过才下发「马达持续震动」指令——产线以"震不震动"肉眼区分。
  Future<void> _finishWithVersionCheck(BluetoothDevice dev) async {
    final sw = _sw ?? (Stopwatch()..start());

    _notifyStage(OtaStage.queryingVersion);
    _log('🔍 升级后查询设备信息与版本号（用于版本比对）...');
    final after = await _queryInfo(
      dev,
      attempts: _infoQueryAttemptsAfter,
    );
    if (_aborted) {
      _finish(OtaResult(success: false, errorMessage: '已取消',
          durationMs: sw.elapsedMilliseconds));
      return;
    }

    if (after != null) {
      _infoAfter = after;
      _versionAfter = after.firmwareVersion;
      _log('📋 升级后版本号: '
          '${after.firmwareVersion.isEmpty ? '（空）' : after.firmwareVersion}');
      _log('📋 升级后设备信息: ${after.describe()}');
    } else {
      _log('❌ 升级后查询设备信息失败，无法完成版本比对');
      _finish(OtaResult.fail(
          '升级后版本查询失败（$_queryCmdLabel 无回包），无法确认升级是否生效，'
          '该台需单独复检',
          durationMs: sw.elapsedMilliseconds));
      return;
    }

    final vBefore = (_versionBefore ?? '').trim();
    final vAfter = (_versionAfter ?? '').trim();

    // 【旧固件兼容】升级前版本号为空 ≠ 失败。
    // 最常见原因：旧固件（如 V1）根本没有 0x93 版本查询接口——
    // 升级照样继续，此时以「升级后能查到版本号」作为升级生效的判据：
    // 该接口是 V2 才有的，能回包即证明固件已经升上来。
    if (vBefore.isEmpty) {
      _log('ℹ️ 升级前版本号未采集到（旧固件大概率无版本查询接口），'
          '不判失败；改以「升级后可查询到版本号」确认升级生效');
    }

    if (vAfter.isEmpty) {
      // 升级后仍查不到版本号：
      // - 若升级前也查不到（旧固件无接口）→ 无法确认升级是否生效，判失败复检；
      // - 若升级前能查到 → 新固件反而查不到了，升级必然有问题，判失败。
      _log('❌ 升级后查询设备信息失败，无法确认升级是否生效');
      _finish(OtaResult.fail(
          vBefore.isEmpty
              ? '升级后版本查询失败（$_queryCmdLabel 无回包）。旧固件本就无此接口，'
                  '升级后仍查不到 → 无法确认升级是否生效，该台需单独复检'
              : '升级后设备未上报版本号（升级前: $vBefore），该台需单独复检',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    if (vBefore.isNotEmpty && vBefore == vAfter) {
      _log('❌ 版本比对未通过：升级前后均为 $vBefore（升级未生效）');
      _finish(OtaResult.fail(
          '版本未变化（升级前 $vBefore → 升级后 $vAfter），升级未生效',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    _log('✅ 版本确认通过：'
        '${vBefore.isEmpty ? '（升级前无接口，未采集）' : vBefore} → $vAfter');

    // 版本比对通过 → 下发马达震动指令并等待一致回包
    _log('📨 下发「马达持续震动」指令（本台升级成功的最终确认）...');
    final cmdOk = await _sendMotorCommand(dev);
    if (_aborted) {
      _finish(OtaResult(success: false, errorMessage: '已取消',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    if (cmdOk) {
      _log('✅✅ 本台彻底完成：'
          '版本 ${vBefore.isEmpty ? '（升级前无接口，未采集）' : vBefore} → $vAfter，'
          '设备已确认，马达将持续震动（产线以此肉眼区分成功设备）');
      _finish(OtaResult.ok(durationMs: sw.elapsedMilliseconds));
    } else {
      _finish(OtaResult.fail('马达震动指令下发失败（未收到一致的设备回包），'
          '该台需单独重试',
          durationMs: sw.elapsedMilliseconds));
    }
  }

  /// 模式 B（关闭「前后版本对比」）：回连成功后**立即**下发震动指令，
  /// 让产线马上看到结果；随后仍查询版本号，只写进记录表、不做判定。
  ///
  /// 判定：OTA 协议成功 + 震动指令收到一致回包 = 成功。
  /// （震动指令失败仍判失败——产线靠震动区分结果，没震动就没法确认。）
  Future<void> _finishWithoutVersionCheck(BluetoothDevice dev) async {
    final sw = _sw ?? (Stopwatch()..start());

    _log('🔧 已关闭「前后版本对比」：回连成功后直接下发震动指令（不比对版本）');
    _notifyStage(OtaStage.verifying);
    _log('📨 下发「马达持续震动」指令（OTA 完成通知）...');
    var cmdOk = await _sendMotorCommand(dev);
    if (_aborted) {
      _finish(OtaResult(success: false, errorMessage: '已取消',
          durationMs: sw.elapsedMilliseconds));
      return;
    }
    if (!cmdOk) {
      // 设备刚重启，NUS 通道偶发未就绪：给一次重试机会
      _log('⚠️ 震动指令首次未确认，1 秒后重试一次...');
      await Future<void>.delayed(const Duration(seconds: 1));
      if (_aborted) {
        _finish(OtaResult(success: false, errorMessage: '已取消',
            durationMs: sw.elapsedMilliseconds));
        return;
      }
      cmdOk = await _sendMotorCommand(dev);
    }

    // 版本号照读（只记录，不比对）——产线数据表仍需前后版本
    _notifyStage(OtaStage.queryingVersion);
    _log('🔍 升级后查询设备信息与版本号（本次只记录，不做比对）...');
    final after = await _queryInfo(
      dev,
      attempts: _infoQueryAttemptsAfter,
    );
    if (after != null) {
      _infoAfter = after;
      _versionAfter = after.firmwareVersion;
      _log('📋 升级后版本号（仅记录）: '
          '${after.firmwareVersion.isEmpty ? '（空）' : after.firmwareVersion}');
      _log('📋 升级后设备信息: ${after.describe()}');
    } else {
      _log('⚠️ 升级后版本查询失败（不影响本台判定，记录表中该列留空）');
    }

    if (_aborted) {
      _finish(OtaResult(success: false, errorMessage: '已取消',
          durationMs: sw.elapsedMilliseconds));
      return;
    }

    final vBefore = (_versionBefore ?? '').trim();
    final vAfter = (_versionAfter ?? '').trim();
    if (cmdOk) {
      _log('✅✅ 本台完成（未做版本比对）：升级前 '
          '${vBefore.isEmpty ? '未采集' : vBefore} → 升级后 '
          '${vAfter.isEmpty ? '未采集' : vAfter}，设备马达持续震动');
      _finish(OtaResult.ok(durationMs: sw.elapsedMilliseconds));
    } else {
      _finish(OtaResult.fail('马达震动指令下发失败（未收到一致的设备回包），'
          '该台需单独重试',
          durationMs: sw.elapsedMilliseconds));
    }
  }

  /// 等待当前设备断开（设备重启会主动断链）。超时返回 false。
  Future<bool> _waitForDeviceDisconnect(Duration timeout) async {
    final device = _device;
    if (device == null) return false;
    final done = Completer<bool>();
    StreamSubscription<BluetoothConnectionState>? sub;
    // connectionState 是 BehaviorSubject，订阅瞬间会推当前状态：
    // 若此刻已是 disconnected，立即完成。
    sub = device.connectionState.listen((state) {
      if (!done.isCompleted &&
          state == BluetoothConnectionState.disconnected) {
        done.complete(true);
      }
    });
    try {
      return await done.future.timeout(timeout, onTimeout: () => false);
    } finally {
      await sub.cancel();
    }
  }

  @override
  void onError(TeLinkStatus? status) {
    // 传输已成功进入后验证阶段后，设备重启会让协议层报"连接中断"，
    // 这属于正常现象，不能覆盖后验证结果。
    if (_postVerifyStarted) {
      _log('（后验证阶段，忽略协议层错误: ${status?.humanReadable ?? '未知'}）');
      return;
    }
    final msg = status == null ? '未知错误' : status.humanReadable;
    if (!_completer!.isCompleted) {
      _finish(OtaResult.fail('OTA 失败: $msg'));
    }
  }

  @override
  void onTimeoutError() {
    if (_postVerifyStarted) {
      _log('（后验证阶段，忽略协议层超时）');
      return;
    }
    if (!_completer!.isCompleted) {
      _finish(OtaResult.fail('OTA 传输超时（设备长时间无回包）'));
    }
  }

  // -------------------- 生命周期/清理 --------------------

  /// 主动中断（用于队列停止）。不打断进行中的 OTA 写入，仅置位标志，
  /// 当前阶段超时或回调到达后才会结束。
  void abort() {
    _aborted = true;
    if (!_completer!.isCompleted) {
      _finish(const OtaResult(success: false, errorMessage: '已取消'));
    }
  }

  OtaResult _cancelledResult(Stopwatch sw) =>
      OtaResult(success: false, errorMessage: '已取消', durationMs: sw.elapsedMilliseconds);

  /// 收尾：统一释放资源、断开连接。确保即使中途异常也不会留下泄漏。
  OtaResult _finish(OtaResult result) {
    // 统一挂载本次采集到的设备信息/版本号（任何失败路径都要带上，
    // 否则产线数据表会缺行内容）。
    final enriched = result.withInfo(
      versionBefore: _versionBefore,
      versionAfter: _versionAfter,
      infoBefore: _infoBefore,
      infoAfter: _infoAfter,
    );

    _overallTimer?.cancel();
    _overallTimer = null;

    _handler?.removeCallback(this);
    _handler?.release();
    _handler = null;

    // 发起断开并保存 Future，供队列在下一台开始前等待连接完全释放。
    // 同一设备多次收尾时复用同一 Future，避免重复 disconnect。
    // keepConnection（特殊设备）：不主动断开，连接交由设备自行重启断开；
    // 整体超时（>5min）的设备视为异常：强制断开清理连接态。
    if (!_keepConnection || _timedOut) {
      _disconnectFuture ??= _device?.disconnect().catchError((_) {});
    }
    _connSub?.cancel();
    _connSub = null;
    _scanSub?.cancel();
    _scanSub = null;

    if (!_completer!.isCompleted) {
      _completer!.complete(enriched);
    }
    _notifyStage(OtaStage.done, enriched.success ? 1 : 0);
    return enriched;
  }

  /// 等待收尾时发起的断开连接完成（供队列在下一台开始前调用，
  /// 确保上一台连接完全释放，避免残留连接干扰下一台扫描）。
  /// 带 3s 超时兜底：超时或未发起断开时直接返回，不阻塞队列。
  Future<void> waitDisconnected() async {
    final f = _disconnectFuture;
    if (f == null) return;
    try {
      await f.timeout(const Duration(seconds: 3));
    } catch (_) {
      // 超时/断开异常不阻塞队列
    }
  }

  void _notifyStage(OtaStage stage, [double progress = 0]) {
    _listener?.call(stage, progress);
  }
}

/// 把 [TeLinkStatus] 转成更可读的中文描述（用于错误展示）。
extension TeLinkStatusX on TeLinkStatus {
  String get humanReadable {
    switch (this) {
      case TeLinkStatus.success:
        return '成功';
      case TeLinkStatus.dataPacketSeqErr:
        return '数据包序号错误';
      case TeLinkStatus.packetInvalid:
        return '无效的 OTA 包';
      case TeLinkStatus.dataCrcErr:
        return '数据 CRC 校验错误';
      case TeLinkStatus.writeFlashErr:
        return '写 Flash 错误';
      case TeLinkStatus.dataUncomplete:
        return '数据不完整（丢包）';
      case TeLinkStatus.flowErr:
        return 'OTA 流程错误';
      case TeLinkStatus.fwCheckErr:
        return '固件 CRC 校验失败';
      case TeLinkStatus.versionCompareErr:
        return '版本号低于当前版本（不支持降级）';
      case TeLinkStatus.pduLenErr:
        return 'PDU 长度错误';
      case TeLinkStatus.firmwareMarkErr:
        return '固件标记错误（非泰凌微 SDK 生成）';
      case TeLinkStatus.fwSizeErr:
        return '固件大小错误';
      case TeLinkStatus.dataPacketTimeout:
        return '包间超时';
      case TeLinkStatus.timeout:
        return 'OTA 总超时';
      case TeLinkStatus.failDueToConnectionTerminate:
        return '连接中断导致失败';
      case TeLinkStatus.totalFwDescriptorsErr:
        return '固件描述符校验错误';
    }
  }
}
