import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../util/a4_log.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 通用系列的蓝牙扫描器（没有 SM 码，只能靠扫描列出来给人勾选）。
///
/// 规则（与参考工程 A4 通用系列一致）：
/// - 扫描时按「蓝牙名称包含」+「信号 ≥ 下限」过滤，只留下符合要求的设备；
/// - 设备按 MAC 去重，信号强度实时更新；
/// - 每 3 秒重排一次（信号强的排前面），并清理 15 秒没再出现的设备；
/// - 「测试一下」= 连上后 0.5 秒立刻断开，让现场人员靠设备反应认人。
///
/// 勾选出来的设备交给 `DeviceSender` 按 MAC 直连下发指令。
/// ═══════════════════════════════════════════════════════════════════
class GenericDevice {
  GenericDevice({
    required this.mac,
    required this.name,
    required this.rssi,
    required this.lastSeen,
  });

  final String mac;
  final String name;
  int rssi;
  DateTime lastSeen;

  String get displayName => name.isEmpty ? '(未命名设备)' : name;
}

class GenericScanner extends ChangeNotifier {
  /// 名称过滤（包含匹配，忽略大小写；空 = 不过滤）。
  String nameFilter = '';

  /// 信号强度下限（dBm）。
  int minRssi = -60;

  static const Duration _reorderInterval = Duration(seconds: 3);
  static const Duration _staleAfter = Duration(seconds: 15);

  bool _scanning = false;
  bool get scanning => _scanning;

  /// 全部扫到过的设备（按 MAC）。展示时再按名称/信号过滤。
  final Map<String, GenericDevice> _all = {};

  StreamSubscription<List<ScanResult>>? _sub;
  Timer? _ticker;

  /// 当前符合过滤条件的设备，按信号从强到弱排序。
  List<GenericDevice> get devices {
    final key = nameFilter.trim().toUpperCase();
    final list = _all.values.where((d) {
      if (d.rssi < minRssi) return false;
      if (key.isEmpty) return true;
      return d.name.toUpperCase().contains(key);
    }).toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    return list;
  }

  /// 修改过滤条件并立即刷新列表。
  void setFilter({String? nameContains, int? rssiFloor}) {
    if (nameContains != null) nameFilter = nameContains;
    if (rssiFloor != null) minRssi = rssiFloor;
    notifyListeners();
  }

  Future<void> start() async {
    if (_scanning) return;
    _scanning = true;
    notifyListeners();

    await _sub?.cancel();
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}

    _sub = FlutterBluePlus.onScanResults.listen(_onResults);

    try {
      await FlutterBluePlus.startScan(
        continuousUpdates: true,
        continuousDivisor: 1,
        androidScanMode: AndroidScanMode.lowLatency,
      );
      A4Log.stage('通用扫描已启动（名称过滤: '
          '${nameFilter.trim().isEmpty ? '不限' : nameFilter.trim()}，'
          '信号 ≥ $minRssi dBm）');
    } catch (e) {
      A4Log.stage('⚠️ 通用扫描启动失败: $e');
    }

    // 每 3 秒重排一次（按信号强弱），顺便清掉久未出现的设备
    _ticker?.cancel();
    _ticker = Timer.periodic(_reorderInterval, (_) {
      _pruneStale();
      notifyListeners();
    });
  }

  Future<void> stop() async {
    if (!_scanning) return;
    _scanning = false;
    _ticker?.cancel();
    _ticker = null;
    await _sub?.cancel();
    _sub = null;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    notifyListeners();
  }

  void _onResults(List<ScanResult> results) {
    var changed = false;
    final now = DateTime.now();
    for (final r in results) {
      final mac = r.device.remoteId.str;
      final name = r.device.platformName.trim();
      final old = _all[mac];
      if (old == null) {
        _all[mac] = GenericDevice(
          mac: mac,
          name: name,
          rssi: r.rssi,
          lastSeen: now,
        );
        changed = true;
      } else {
        old.lastSeen = now;
        if ((old.rssi - r.rssi).abs() >= 3) {
          old.rssi = r.rssi;
          changed = true;
        }
        // 有些设备先出 MAC 后出名字，名字补上时也要刷新
        if (old.name.isEmpty && name.isNotEmpty) {
          _all[mac] = GenericDevice(
            mac: mac,
            name: name,
            rssi: r.rssi,
            lastSeen: now,
          );
          changed = true;
        }
      }
    }
    if (changed) notifyListeners();
  }

  void _pruneStale() {
    final now = DateTime.now();
    _all.removeWhere((_, d) => now.difference(d.lastSeen) > _staleAfter);
  }

  /// 测试连接：连上后 0.5 秒立刻断开（让现场靠设备反应认出是哪一台）。
  /// 返回 null 表示成功，否则返回错误说明。
  Future<String?> testConnect(String mac) async {
    final wasScanning = _scanning;
    if (wasScanning) await stop();

    final device = BluetoothDevice.fromId(mac);
    try {
      await device.connect(
        timeout: const Duration(seconds: 10),
        autoConnect: false,
      );
    } catch (e) {
      if (wasScanning) await start();
      return '连接失败：$e';
    }

    // 连接成功后停 0.5 秒：设备这时的反应（响/震/亮）就是它的身份标识
    await Future<void>.delayed(const Duration(milliseconds: 500));
    try {
      await device.disconnect();
    } catch (_) {}

    if (wasScanning) await start();
    return null;
  }

  void clear() {
    _all.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _sub?.cancel();
    try {
      FlutterBluePlus.stopScan();
    } catch (_) {}
    super.dispose();
  }
}
