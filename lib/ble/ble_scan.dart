import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../series/series_profile.dart';
import 'ble_permissions.dart';

/// 扫到的一台设备（列表里的一行）。
class ScanCandidate {
  ScanCandidate({
    required this.device,
    required this.name,
    required this.rssi,
  }) : lastSeen = DateTime.now();

  final BluetoothDevice device;
  String name;
  int rssi;
  DateTime lastSeen;

  String get mac => device.remoteId.str;

  String get displayName => name.trim().isEmpty ? '(未命名设备)' : name.trim();
}

/// 扫描控制器 —— 按「系列档案」过滤广播包。
///
/// 基座里唯一的扫描入口：给什么系列就只认这个系列的广播包。
/// 换系列 = 换一个 [SeriesProfile]，这个类不用改。
class BleScanController extends ChangeNotifier {
  BleScanController(this.profile) {
    _scanStateSub = FlutterBluePlus.isScanning.listen((value) {
      if (_scanning == value) return;
      _scanning = value;
      notifyListeners();
    });
  }

  final SeriesProfile profile;

  static const Duration _staleAfter = Duration(seconds: 15);
  static const Duration _scanWindow = Duration(seconds: 30);

  bool _scanning = false;
  bool get scanning => _scanning;

  String? _error;
  String? get error => _error;

  /// 最近一次权限检查的结果（页面据此显示「去开定位 / 去设置」按钮）。
  BlePermissionResult _permission = BlePermissionResult.pass;
  BlePermissionResult get permission => _permission;

  /// 本次扫到的、符合过滤条件的设备（按 MAC 去重）。
  final Map<String, ScanCandidate> _found = {};

  BleMatchRule? _rule;
  StreamSubscription<List<ScanResult>>? _sub;
  StreamSubscription<bool>? _scanStateSub;
  Timer? _pruneTimer;
  Completer<ScanCandidate?>? _firstMatch;

  /// 当前生效的过滤规则（扫码连时会被「按码生成的规则」覆盖）。
  BleMatchRule get activeRule => _rule ?? profile.defaultRule;

  // ── 现场手动过滤（SN 烧录的搜索页用：名称包含 + 信号下限）──────

  String _nameKeyword = '';
  int _minRssi = -100;

  /// 蓝牙名称必须包含的关键字（空 = 不按名字过滤）。
  String get nameKeyword => _nameKeyword;

  /// 信号强度下限（dBm，越大越严）。
  int get minRssi => _minRssi;

  /// 改过滤条件：清空已扫到的列表，免得旧结果留在界面上误导人。
  void setFilter({String? nameKeyword, int? minRssi}) {
    final nextName = nameKeyword?.trim() ?? _nameKeyword;
    final nextRssi = minRssi ?? _minRssi;
    if (nextName == _nameKeyword && nextRssi == _minRssi) return;
    _nameKeyword = nextName;
    _minRssi = nextRssi;
    _found.clear();
    notifyListeners();
  }

  /// 候选设备，信号强的排前面。
  List<ScanCandidate> get candidates {
    final list = _found.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    return list;
  }

  /// 开始扫描。
  ///
  /// [code] 不为空时，用「这个码」生成的规则过滤（按码找人）；
  /// 为空则用系列默认规则（人工在列表里挑）。
  Future<void> start({String? code}) async {
    await stop();
    _error = null;
    _found.clear();
    _rule = (code == null || code.trim().isEmpty)
        ? null
        : profile.ruleForCode(code);
    _firstMatch = Completer<ScanCandidate?>();

    final permission = await BlePermissions.ensure();
    _permission = permission;
    if (!permission.ok) {
      _error = permission.error;
      notifyListeners();
      return;
    }
    _error = null;

    _sub = FlutterBluePlus.onScanResults.listen(_onResults);
    try {
      await FlutterBluePlus.startScan(
        timeout: _scanWindow,
        androidScanMode: AndroidScanMode.lowLatency,
        continuousUpdates: true,
        continuousDivisor: 1,
      );
    } catch (e) {
      _error = '启动扫描失败：$e';
    }

    _pruneTimer?.cancel();
    _pruneTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _pruneStale();
      notifyListeners();
    });
    notifyListeners();
  }

  /// 等第一台符合规则的设备出现（超时返回 null）。
  ///
  /// 配合 `start(code: …)` 用：扫到即返回，交给连接层去连。
  Future<ScanCandidate?> waitForFirstMatch(Duration timeout) {
    final completer = _firstMatch;
    if (completer == null) return Future<ScanCandidate?>.value(null);
    return completer.future.timeout(timeout, onTimeout: () => null);
  }

  Future<void> stop() async {
    _pruneTimer?.cancel();
    _pruneTimer = null;
    await _sub?.cancel();
    _sub = null;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    _scanning = false;
    final pending = _firstMatch;
    if (pending != null && !pending.isCompleted) pending.complete(null);
    notifyListeners();
  }

  void clear() {
    _found.clear();
    notifyListeners();
  }

  void _onResults(List<ScanResult> results) {
    final rule = activeRule;
    final now = DateTime.now();
    var changed = false;

    for (final result in results) {
      if (!rule.matches(result)) continue;
      final name = result.device.platformName.trim();
      // 没名字的设备现场没法认，直接不列（和旧 App 的搜索页一致）
      if (name.isEmpty) continue;
      if (_nameKeyword.isNotEmpty &&
          !name.toUpperCase().contains(_nameKeyword.toUpperCase())) {
        continue;
      }
      if (result.rssi < _minRssi) continue;
      final mac = result.device.remoteId.str;
      final old = _found[mac];
      if (old == null) {
        _found[mac] =
            ScanCandidate(device: result.device, name: name, rssi: result.rssi);
        changed = true;
      } else {
        old.lastSeen = now;
        if ((old.rssi - result.rssi).abs() >= 2) {
          old.rssi = result.rssi;
          changed = true;
        }
        if (old.name != name) {
          old.name = name;
          changed = true;
        }
      }
    }

    if (changed) {
      _completeFirstMatch();
      notifyListeners();
    }
  }

  void _completeFirstMatch() {
    final completer = _firstMatch;
    if (completer == null || completer.isCompleted) return;
    final list = candidates;
    if (list.isNotEmpty) completer.complete(list.first);
  }

  void _pruneStale() {
    final now = DateTime.now();
    _found.removeWhere((_, d) => now.difference(d.lastSeen) > _staleAfter);
  }

  @override
  void dispose() {
    _pruneTimer?.cancel();
    _sub?.cancel();
    _scanStateSub?.cancel();
    try {
      FlutterBluePlus.stopScan();
    } catch (_) {}
    super.dispose();
  }
}
