import 'package:flutter/material.dart';

import 'burn/burn_config.dart';
import 'burn/burn_history.dart';
import 'burn/burn_table.dart';
import 'scan_input/scan_input.dart';
import 'ui/series_select_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// SN 烧录（蓝牙 SM 码烧录）。
///
/// 楼体结构：
///   一楼 选系列（自营 / T11 可用，其余占坑）
///   → 二楼 烧录方法（单个号码 / 表格 SN / 表格 HEX）+ 列配置 + 表格 + 记录 + 服务特征
///   → 三楼 蓝牙搜索
///   → 四楼 烧录（拼包下发 → 等回包 → 补结束指令 → 断开回搜索页）
/// ═══════════════════════════════════════════════════════════════════
void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // 先把落盘的配置读起来，进页面不用等
  ScanInput.config.load();
  ScanInput.codeLists.load();
  BurnConfig.instance.load();
  BurnTable.instance.loadIfNeeded();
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
