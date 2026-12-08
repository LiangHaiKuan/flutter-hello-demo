import 'package:flutter/material.dart';

import '../ble/ble_link.dart';
import '../series/series_profile.dart';

/// 装修层能拿到的东西：本系列档案 + 扫码结果 + 已建好的蓝牙通道。
class SeriesSession {
  SeriesSession({
    required this.profile,
    required this.codes,
    required this.link,
  });

  final SeriesProfile profile;

  /// 「① 扫码输入」返回的码（一行一个），没扫过就是空列表。
  final List<String> codes;

  /// 「② 蓝牙连接」建好的通道：`link.write()` 发，`link.inbound` 收。
  final BleLink link;
}

/// ═══════════════════════════════════════════════════════════════════
/// ★ 装修入口 ★ —— 以后每个系列的业务界面都写在这个函数里。
///
/// 底座已经把三件事办好了：选系列、扫码输入、按协议连蓝牙。
/// 这里只负责「连上之后干什么」：
///   - 例子：OTA 升级、下发指令、读取设备信息、写生产记录…
///
/// 返回 null = 这个系列还没装修，工作台显示「业务区（待装修）」占位。
/// 底座代码（main / series / ble / workbench）一行都不用动。
///
/// 写法示例：
/// ```dart
/// Widget? buildSeriesPanel(BuildContext context, SeriesSession session) {
///   switch (session.profile.id) {
///     case 'A4':
///       return A4OtaPanel(session: session);
///     case 'T11':
///       return T11Panel(session: session);
///     default:
///       return null;
///   }
/// }
/// ```
/// ═══════════════════════════════════════════════════════════════════
Widget? buildSeriesPanel(BuildContext context, SeriesSession session) {
  switch (session.profile.id) {
    // 每装修一个系列，就在这里加一个 case。
    // case 'A4':
    //   return const A4OtaPanel();
    default:
      return null;
  }
}
