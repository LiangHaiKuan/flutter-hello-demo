import 'package:flutter/material.dart';

import 'scan_input/scan_input.dart';
import 'ui/series_select_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 设备工具基座（底座）。
///
/// 楼体结构固定：
///   一楼 选系列  →  房间 ①扫码输入 ②蓝牙连接 ③业务区（装修）
///
/// 底座只做「选系列 / 输入码 / 连蓝牙」三件确定的事，
/// 各系列具体干什么活，全部集中在 `lib/ui/series_panel_registry.dart`。
/// ═══════════════════════════════════════════════════════════════════
void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // 扫码黑箱的配置与黑白名单：启动先 load，进扫码页就不用等
  ScanInput.config.load();
  ScanInput.codeLists.load();

  runApp(const DeviceToolkitApp());
}

class DeviceToolkitApp extends StatelessWidget {
  const DeviceToolkitApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '设备工具基座',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1976D2),
        useMaterial3: true,
      ),
      home: const SeriesSelectPage(),
    );
  }
}
