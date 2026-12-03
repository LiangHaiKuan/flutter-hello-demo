import 'package:flutter/material.dart';

import 'ui/series_select_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BatchSendApp());
}

/// 蓝牙批量下发指令工具。
///
/// 入口固定为「系列选择页」：每次打开 App 先选系列（不同系列 = 不同的
/// 设备连接策略 + 各自独立的蓝牙参数），选错需彻底关闭 App 重开。
class BatchSendApp extends StatelessWidget {
  const BatchSendApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '蓝牙批量下发指令',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1976D2),
        useMaterial3: true,
        brightness: Brightness.light,
      ),
      home: const SeriesSelectPage(),
    );
  }
}
