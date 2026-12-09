import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'burn/burn_history.dart';
import 'scan_input/scan_input.dart';
import 'ui/series_select_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// SN 烧录（蓝牙 SM 码烧录）。
///
/// 楼体结构：
///   一楼 选系列（自营 / T11 可用，其余占坑）
///   → 二楼 烧录方法 + 列配置 + 表格 + 记录 + 服务与指令（⑤⑥合一）
///   → 三楼 蓝牙搜索
///   → 四楼 烧录（两系列各用各的协议）
///
/// 两个可用系列**完全独立**：配置、表格、记录、协议各存各的。
/// ═══════════════════════════════════════════════════════════════════
void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Release 包某个控件崩了，默认是一片灰屏 —— 现场完全没法查。
  // 换成「浅红底 + 出错原因」，截图发过来就能定位是哪一行出的问题。
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Container(
      color: const Color(0xFFFFEBEE),
      padding: const EdgeInsets.all(14),
      alignment: Alignment.topLeft,
      child: SingleChildScrollView(
        child: Text(
          '界面出错了（把这段截图发给开发）：\n\n${details.exceptionAsString()}',
          style: const TextStyle(
            color: Color(0xFFB71C1C),
            fontSize: 12,
            height: 1.45,
          ),
        ),
      ),
    );
  };

  // 先把落盘的配置读起来，进页面不用等
  ScanInput.config.load();
  ScanInput.codeLists.load();
  BurnHistory.instance.loadIfNeeded();

  runApp(const SnBurnApp());
}

class SnBurnApp extends StatelessWidget {
  const SnBurnApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SN烧录',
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
