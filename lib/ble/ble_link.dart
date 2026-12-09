import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../series/series_profile.dart';

/// 连接状态（工作台上那个小圆点的颜色由它决定）。
enum BleLinkState { idle, connecting, discovering, ready, failed }

/// 统一蓝牙连接层 —— 全线共用，**各系列不用改这里**。
///
/// 一次 [connect] 完成：
///   1. 连上设备；
///   2. 申请 MTU；
///   3. 发现服务，按 [SeriesProfile.protocol] 定位「写入通道 / 通知通道」；
///   4. 打开通知，把设备发来的数据挂到 [inbound] 广播流上。
///
/// 之后的业务（OTA、下发指令、读数据）只需要：
///   - `link.write(bytes)` 发；
///   - `link.inbound.listen(...)` 收。
/// 断线、切设备、异常清理都在这层做完。
class BleLink extends ChangeNotifier {
  BleLink(this.profile, {SeriesProtocol? protocol, this.strictChannels = false})
      : _protocol = protocol ?? profile.protocol;

  final SeriesProfile profile;

  /// 当前使用的 GATT 通道。默认取系列档案里的协议，
  /// 业务层可以在连接前用 [setProtocol] 换成现场配置的 UUID。
  SeriesProtocol _protocol;
  SeriesProtocol get protocol => _protocol;

  /// true = UUID 找不到就报错（现场配了 UUID 就必须按它来，不能瞎猜别的特征）；
  /// false = 找不到就退化为第一个可写/可通知特征（基座原来的宽松行为）。
  final bool strictChannels;

  /// 换一套 GATT 通道（只在没连接时生效，避免连到一半改配置）。
  void setProtocol(SeriesProtocol next) {
    if (_state == BleLinkState.connecting ||
        _state == BleLinkState.discovering ||
        _state == BleLinkState.ready) {
      return;
    }
    _protocol = next;
    notifyListeners();
  }

  BleLinkState _state = BleLinkState.idle;
  BleLinkState get state => _state;

  String? _error;
  String? get error => _error;

  BluetoothDevice? _device;
  BluetoothDevice? get device => _device;

  int _serviceCount = 0;
  int get serviceCount => _serviceCount;

  bool _hasWrite = false;
  bool get hasWriteChannel => _hasWrite;

  bool _hasNotify = false;
  bool get hasNotifyChannel => _hasNotify;

  BluetoothCharacteristic? _writeChar;
  BluetoothCharacteristic? _notifyChar;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _connSub;

  final StreamController<List<int>> _inbound =
      StreamController<List<int>>.broadcast();

  /// 设备发来的数据（已按 MTU 分包，原样吐出，拼帧由业务层负责）。
  Stream<List<int>> get inbound => _inbound.stream;

  bool get isReady => _state == BleLinkState.ready;

  String get deviceName {
    final name = _device?.platformName ?? '';
    return name.trim().isEmpty ? '(未命名设备)' : name.trim();
  }

  String get deviceMac => _device?.remoteId.str ?? '';

  String get statusText => switch (_state) {
        BleLinkState.idle => '未连接',
        BleLinkState.connecting => '连接中…',
        BleLinkState.discovering => '发现服务…',
        BleLinkState.ready => '已连接',
        BleLinkState.failed => '连接失败',
      };

  /// 连上并准备好收发通道。返回 true = 可以开始发业务数据了。
  Future<bool> connect(BluetoothDevice target) async {
    if (_state == BleLinkState.connecting || _state == BleLinkState.discovering) {
      return false;
    }
    await disconnect();
    _device = target;
    _error = null;
    _setState(BleLinkState.connecting);

    // 连接前必须停扫描，否则部分机型连不上
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}

    try {
      await target.connect(
        timeout: const Duration(seconds: 15),
        autoConnect: false,
      );
    } catch (e) {
      _error = '连接失败：${_friendly(e)}';
      _device = null;
      _setState(BleLinkState.failed);
      return false;
    }

    // 设备自己掉了（关机/走远）也要把界面状态拉回「未连接」，
    // 否则现场会以为还连着，一直发数据没人应。
    await _connSub?.cancel();
    _connSub = target.connectionState.listen((s) {
      if (s != BluetoothConnectionState.disconnected) return;
      if (_state != BleLinkState.ready) return;
      _error = '设备已断开连接';
      _notifySub?.cancel();
      _notifySub = null;
      _writeChar = null;
      _notifyChar = null;
      _hasWrite = false;
      _hasNotify = false;
      _setState(BleLinkState.idle);
    });

    _setState(BleLinkState.discovering);

    // MTU 申请失败不影响收发，静默忽略
    try {
      await target.requestMtu(_protocol.requestMtu);
    } catch (_) {}

    List<BluetoothService> services;
    try {
      services = await target.discoverServices();
    } catch (e) {
      _error = '服务发现失败：${_friendly(e)}';
      await _teardown();
      _setState(BleLinkState.failed);
      return false;
    }

    _serviceCount = services.length;
    _locateChannels(services);

    if (strictChannels && (_writeChar == null || _notifyChar == null)) {
      _error = '无法找到该服务和特征（检查「服务和特征」里的 UUID 是否和设备一致）';
      await _teardown();
      _setState(BleLinkState.failed);
      return false;
    }

    if (_notifyChar != null) {
      try {
        await _notifyChar!.setNotifyValue(true);
        _notifySub = _notifyChar!.onValueReceived.listen(_inbound.add);
      } catch (e) {
        _error = '打开通知失败：${_friendly(e)}（不影响写入）';
      }
    }

    _setState(BleLinkState.ready);
    return true;
  }

  /// 发数据。带响应写失败会自动降级为无响应写。
  Future<bool> write(List<int> bytes, {bool withoutResponse = false}) async {
    final channel = _writeChar;
    if (channel == null) {
      _error = '还没有可用的写入通道，先连接设备';
      notifyListeners();
      return false;
    }
    try {
      await channel.write(bytes, withoutResponse: withoutResponse);
      return true;
    } catch (e) {
      if (!withoutResponse) {
        try {
          await channel.write(bytes, withoutResponse: true);
          return true;
        } catch (e2) {
          _error = '写入失败：${_friendly(e2)}';
          notifyListeners();
          return false;
        }
      }
      _error = '写入失败：${_friendly(e)}';
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    await _teardown();
    _error = null;
    _setState(BleLinkState.idle);
  }

  /// 按协议定位写入/通知通道；[strictChannels] 为 false 时，
  /// 协议里的 UUID 找不到就退化为第一个可用特征。
  void _locateChannels(List<BluetoothService> services) {
    final protocol = _protocol;
    BluetoothCharacteristic? write;
    BluetoothCharacteristic? notify;

    for (final service in services) {
      final serviceMatched =
          service.uuid.str.toLowerCase() == protocol.serviceUuid.toLowerCase();
      if (!serviceMatched) continue;
      for (final c in service.characteristics) {
        final uuid = c.uuid.str.toLowerCase();
        if (uuid == protocol.writeCharUuid.toLowerCase()) write ??= c;
        if (uuid == protocol.notifyCharUuid.toLowerCase()) notify ??= c;
      }
    }

    if (!strictChannels) {
      write ??= _firstWritable(services);
      notify ??= _firstNotifiable(services);
    }

    _writeChar = write;
    _notifyChar = notify;
    _hasWrite = write != null;
    _hasNotify = notify != null;
  }

  static BluetoothCharacteristic? _firstWritable(
      List<BluetoothService> services) {
    for (final service in services) {
      for (final c in service.characteristics) {
        if (c.properties.write || c.properties.writeWithoutResponse) return c;
      }
    }
    return null;
  }

  static BluetoothCharacteristic? _firstNotifiable(
      List<BluetoothService> services) {
    for (final service in services) {
      for (final c in service.characteristics) {
        if (c.properties.notify || c.properties.indicate) return c;
      }
    }
    return null;
  }

  Future<void> _teardown() async {
    await _notifySub?.cancel();
    _notifySub = null;
    await _connSub?.cancel();
    _connSub = null;
    final notify = _notifyChar;
    if (notify != null) {
      try {
        await notify.setNotifyValue(false);
      } catch (_) {}
    }
    final dev = _device;
    if (dev != null) {
      try {
        await dev.disconnect();
      } catch (_) {}
    }
    _device = null;
    _writeChar = null;
    _notifyChar = null;
    _serviceCount = 0;
    _hasWrite = false;
    _hasNotify = false;
  }

  void _setState(BleLinkState next) {
    if (_state == next) {
      notifyListeners();
      return;
    }
    _state = next;
    notifyListeners();
  }

  static String _friendly(Object e) {
    final text = e.toString();
    if (text.contains('already connected')) return '设备已连接';
    if (text.contains('timeout') || text.contains('Timeout')) {
      return '超时（设备没响应，靠近一点再试）';
    }
    return text;
  }

  @override
  void dispose() {
    _notifySub?.cancel();
    _connSub?.cancel();
    _inbound.close();
    final dev = _device;
    if (dev != null) {
      try {
        dev.disconnect();
      } catch (_) {}
    }
    super.dispose();
  }
}
