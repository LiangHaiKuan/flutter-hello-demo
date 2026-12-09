import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';

/// 权限检查结果。
class BlePermissionResult {
  const BlePermissionResult({
    this.error,
    this.locationServiceOff = false,
    this.canOpenSettings = false,
    this.sdkInt = 0,
  });

  /// null = 可以扫；否则是给现场看的中文原因。
  final String? error;

  /// Android 11 及以下：定位权限给了，但系统「位置信息」总开关是关的。
  /// 这种情况扫描会静默返回空列表（一个设备都扫不到），必须提醒去打开。
  final bool locationServiceOff;

  /// 是否被永久拒绝（要跳系统设置）。
  final bool canOpenSettings;

  final int sdkInt;

  bool get ok => error == null && !locationServiceOff;

  static const BlePermissionResult pass =
      BlePermissionResult();
}

/// 蓝牙/定位权限申请（Android）。
///
/// **版本分界是这里唯一的关键**：
///   - Android 12+（API 31+）：只需要「附近的设备」两个权限
///     （BLUETOOTH_SCAN / CONNECT，manifest 里带了 neverForLocation，
///     所以**不要**再去要定位，否则会无端报「缺少定位权限」）；
///   - Android 11 及以下（API ≤30）：扫描 BLE 必须给定位权限，
///     并且系统「位置信息」总开关必须是开的，否则一个设备都扫不到。
class BlePermissions {
  BlePermissions._();

  static int _sdkCache = 0;

  static Future<int> sdkInt() async {
    if (_sdkCache != 0) return _sdkCache;
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      _sdkCache = info.version.sdkInt;
    } catch (_) {
      _sdkCache = 0;
    }
    return _sdkCache;
  }

  /// 申请扫描所需权限。
  static Future<BlePermissionResult> ensure() async {
    if (!Platform.isAndroid) return BlePermissionResult.pass;

    final sdk = await sdkInt();
    // sdk == 0 表示拿不到版本（极少见），按新系统处理，避免无端要定位
    final isNewAndroid = sdk == 0 || sdk >= 31;

    final need = <Permission>[
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      if (!isNewAndroid) Permission.locationWhenInUse,
    ];

    final statuses = await need.request();

    final denied = <Permission>[];
    var permanently = false;
    for (final p in need) {
      final st = statuses[p] ?? await p.status;
      if (st.isGranted || st.isLimited) continue;
      denied.add(p);
      if (st.isPermanentlyDenied) permanently = true;
    }

    if (denied.isNotEmpty) {
      final names = denied.map(_label).join('、');
      final head = permanently
          ? '缺少权限：$names。已被永久拒绝，请到「系统设置 → 应用 → 权限」里手动打开'
          : '缺少权限：$names';
      final tail = isNewAndroid
          ? '（安卓 12 及以上只需要「附近的设备」权限）'
          : '（安卓 11 及以下扫描蓝牙必须给定位权限，否则扫不到任何设备）';
      return BlePermissionResult(
        error: '$head$tail',
        canOpenSettings: permanently,
        sdkInt: sdk,
      );
    }

    // 安卓 11 及以下：权限给了还不够，系统定位总开关关着照样扫不到
    if (!isNewAndroid) {
      final service = await Permission.location.serviceStatus;
      if (!service.isEnabled) {
        return BlePermissionResult(
          locationServiceOff: true,
          error: '系统「位置信息」开关是关的。安卓 11 及以下必须打开定位开关，'
              '否则蓝牙扫描结果为空（设备列表一直是 0 台）',
          sdkInt: sdk,
        );
      }
    }

    return BlePermissionResult(sdkInt: sdk);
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
