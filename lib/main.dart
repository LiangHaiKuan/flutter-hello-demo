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
