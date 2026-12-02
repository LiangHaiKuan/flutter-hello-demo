import 'package:flutter/material.dart';

import 'src/code_list_store.dart';
import 'src/scan_input_store.dart';
import 'src/scan_page.dart';

export 'src/code_list_store.dart' show CodeListStore;
export 'src/scan_input_store.dart' show ScanInputStore;

/// ═══════════════════════════════════════════════════════════════════
/// 扫码输入模块（黑箱子）——对外唯一入口。
///
/// 用法（宿主 App 里只需这一行）：
/// ```dart
/// final codes = await ScanInput.open(context);
/// // codes 是一行一个码的字符串列表；用户取消返回 null。
/// ```
///
/// 行为：
/// - 一个按钮进入 → 摄像头扫码 → 返回一串文本数据（List<String>）；
/// - 配置「扫码个数 = 1」：扫到第一个即自动返回一行，不用点确定；
/// - 其它个数：点「确定」返回已扫的多行；
/// - 扫码配置 / 黑白名单自动持久化，下次进入自动恢复；
/// - 黑白名单在扫码时即时拦截。
///
/// 模块内部实现全在 src/ 下，宿主不需要关心。
/// ═══════════════════════════════════════════════════════════════════
class ScanInput {
  ScanInput._();

  /// 全局共享的配置与名单仓库（跨次进入保持，且已落盘）。
  static final ScanInputStore config = ScanInputStore(seriesId: 'c3');
  static final CodeListStore codeLists = CodeListStore(seriesId: 'c3');

  /// 打开扫码输入页，返回结果码列表（一行一个）。
  /// 用户按系统返回键取消时返回 null。
  static Future<List<String>?> open(BuildContext context) {
    return Navigator.of(context).push<List<String>>(
      MaterialPageRoute(
        builder: (_) => ScanPage(store: config, codeLists: codeLists),
      ),
    );
  }
}
