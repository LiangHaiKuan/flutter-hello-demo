import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// 设备 SN 解析工具。
///
/// 逻辑移植自主项目 `lib/telecom/ble/util/ble_device_util.dart` 的 `BleDeviceUtil`：
/// 设备在 BLE 广播的 Manufacturer Data 中携带 16 字节设备号，SN 由其中所有
/// ASCII `0x30`-`0x39`（即字符 '0'-'9'）的字节按顺序拼接而成。
///
/// 本 demo 用它从扫描结果中解析出 SN，与用户输入的目标 SN 比对，实现定向连接。
class SnParser {
  SnParser._();

  /// 从扫描结果的 manufacturerData 解析设备 SN。
  ///
  /// 返回空串表示该广播不是目标设备格式（manufacturerData 为空或长度不是 16 字节）。
  static String fromScanResult(ScanResult result) {
    final manufacturerData = result.advertisementData.manufacturerData;
    if (manufacturerData.isEmpty) {
      return '';
    }
    final deviceNoData = manufacturerData.values.first;
    return fromBytes(deviceNoData);
  }

  /// 从 16 字节设备号数据解析 SN。
  ///
  /// 规则（与主项目完全一致）：
  /// - 要求 [deviceNoData] 长度为 16，否则返回空串；
  /// - 只保留 ASCII `0x30`-`0x39`（字符 '0'-'9'）的字节，按顺序拼接；
  /// - SN 长度 = 数字字符的个数（不固定）。
  static String fromBytes(List<int> deviceNoData) {
    if (deviceNoData.length != 16) return '';
    final buf = StringBuffer();
    for (final b in deviceNoData) {
      if (b >= 0x30 && b <= 0x39) {
        buf.writeCharCode(b);
      }
    }
    return buf.toString();
  }
}
