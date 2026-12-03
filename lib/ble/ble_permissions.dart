import 'dart:io';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

/// BLE 运行时权限与蓝牙开关检查。
///
/// Android 12+ 需要 BLUETOOTH_SCAN/BLUETOOTH_CONNECT；Android 11 及以下需要定位；
/// iOS 只需 Info.plist 中的描述，系统在首次使用蓝牙时弹窗。
class BlePermissions {
  BlePermissions._();

  /// 确保所有必要权限已授予。返回 null 表示一切就绪，否则返回缺失描述。
  static Future<String?> ensureAllGranted() async {
    // 1. 蓝牙适配器开关
    final adapterOn = await FlutterBluePlus.adapterState.first
        .timeout(const Duration(seconds: 2), onTimeout: () => BluetoothAdapterState.unknown);
    if (adapterOn != BluetoothAdapterState.on) {
      return '蓝牙未开启，请在系统设置中打开蓝牙';
    }

    // 2. 定位权限（Android 扫描 BLE 需要）
    if (Platform.isAndroid) {
      final location = await Permission.locationWhenInUse.request();
      if (!location.isGranted) {
        return '需要定位权限才能扫描蓝牙设备，请在设置中授予';
      }

      // Android 12+ 的 BLE 细分权限
      final sdk = _androidSdkInt();
      if (sdk != null && sdk >= 31) {
        final scan = await Permission.bluetoothScan.request();
        final connect = await Permission.bluetoothConnect.request();
        if (!scan.isGranted) return '需要蓝牙扫描权限，请在设置中授予';
        if (!connect.isGranted) return '需要蓝牙连接权限，请在设置中授予';
      }
    }

    return null; // 全部就绪
  }

  // 读取 Android SDK 版本（通过 Platform.environment 不直接可得，这里用 try）。
  static int? _androidSdkInt() {
    // permission_handler 的 Permission.bluetoothScan 在 <31 时是 no-op，
    // 所以即便拿不到 SDK 版本也不影响逻辑，这里仅为优化提示。
    return Platform.isAndroid ? 31 : null; // 保守按 12+ 处理，多余请求会被系统忽略
  }
}
