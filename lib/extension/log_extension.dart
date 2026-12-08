import '../util/a4_log.dart';

/// 轻量日志扩展（替代主项目依赖 logger/date_time_util 的 [LogExtension]）。
///
/// 提供 `printX / printI / printD / printE` 四个方法，签名与主项目 `log_extension.dart`
/// 完全一致，使从主项目拷贝过来的 TeLink OTA 协议层（`telink_ota_handler.dart` 等）
/// 无需修改任何一行即可编译运行。
///
/// 【日志分级改造 2026-11-13】
/// - `printX/printI/printD` 属于底层逐包细节（含 256 字节 hex dump），
///   转发到 [A4Log.detail]：默认不输出，只在 verbose 模式下输出。
/// - `printE` 属于错误，转发到 [A4Log.stage]：永远输出（中文前缀 [A4STAGE]）。
/// 这样产线看到的窗口只有低频中文阶段日志，不再被逐包日志刷爆。
extension LogExtension on Object {
  /// 通用日志（等价主项目 printX / printI）→ 细节级，默认静默
  void printX(String printMsg) {
    A4Log.detail('$runtimeType | $printMsg');
  }

  /// Info 级别 → 细节级
  void printI(String printMsg) => printX(printMsg);

  /// Debug 级别 → 细节级
  void printD(String printMsg) => printX(printMsg);

  /// Error 级别 → 阶段级，永远输出（带 [E] 标记）
  void printE(String printMsg) {
    A4Log.stage('❌ 异常 | $runtimeType | $printMsg');
  }
}
