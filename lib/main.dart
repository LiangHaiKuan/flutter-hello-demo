import 'package:flutter/material.dart';

import 'ui/series_select_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OtaApp());
}

/// 多系列批量 OTA 工具。
/// 入口固定为「系列选择页」：每次打开 App 先选系列，选错需彻底关闭 App 重开。
class OtaApp extends StatelessWidget {
  const OtaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '批量OTA升级工具',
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
