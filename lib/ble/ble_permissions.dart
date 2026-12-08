import 'dart:io';

import 'package:permission_handler/permission_handler.dart';

/// 蓝牙/定位权限申请（Android）。
///
/// Android 12+ 要 BLUETOOTH_SCAN + BLUETOOTH_CONNECT；
/// Android 11 及以下扫描 BLE 必须给定位权限，否则扫不到任何设备。
class BlePermissions {
  BlePermissions._();

  /// 申请扫描所需权限。
  ///
  /// 返回 null = 全给了，可以扫；否则返回给现场人员看的中文原因。
  static Future<String?> ensure() async {
    if (!Platform.isAndroid) return null;

    final statuses = await <Permission>[
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();

    final denied = statuses.entries
        .where((e) => !e.value.isGranted && !e.value.isLimited)
        .toList();
    if (denied.isEmpty) return null;

    final permanentlyDenied = denied.any((e) => e.value.isPermanentlyDenied);
    final names = denied.map((e) => _label(e.key)).join('、');
    if (permanentlyDenied) {
      return '缺少权限：$names。已被永久拒绝，请到「系统设置 → 应用 → 权限」里手动打开';
    }
    return '缺少权限：$names，没有权限扫描不到蓝牙设备';
  }

  /// 跳系统设置页（权限被永久拒绝时用）。
  static Future<void> openSettings() => openAppSettings();

  static String _label(Permission p) {
    if (p == Permission.bluetoothScan || p == Permission.bluetoothConnect) {
      return '附近设备（蓝牙）';
    }
    if (p == Permission.locationWhenInUse || p == Permission.location) {
      return '定位（安卓 11 及以下扫蓝牙必需）';
    }
    return p.toString();
  }
}
