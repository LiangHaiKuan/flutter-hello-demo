import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// 【框架占位·暂未接入】固件版本号闭环校验器。
///
/// ═══════════════════════════════════════════════════════════════
/// 后续规划的完整闭环（本文件只搭框架，等马达震动指令链路验证
/// 稳定后再实施）：
///
///   1. OTA 前   → 连接设备 → 下发「查询版本号」指令 → 记录 oldVersion
///   2. OTA 传输 → 现有 TeLink OTA 流程
///   3. 设备重启 → 等待断开 → 回连（复用 OtaRunner 现有逻辑）
///   4. OTA 后   → 回连成功 → 再发「查询版本号」指令 → 得到 newVersion
///   5. 判定     → oldVersion != newVersion  → 确认升级成功
///              → oldVersion == newVersion  → 判定升级未生效（失败）
///   6. 确认成功 → 才下发马达震动指令（DeviceCommandClient）
///
/// 设计意图：
/// - 马达震动指令是"产线通知"手段，版本比对是"技术确认"手段；
///   两者结合后，产线肉眼可辨 + 后台日志可追溯。
/// - 查询版本号的指令字节尚未从设备端协议确认，确认后填入
///   [queryVersion] 并去掉占位实现。
/// - 接入点：OtaRunner._runPostOtaVerify() 中，在发送马达指令之前
///   先调用 [queryVersion]，与 OTA 前记录的版本比对。
/// ═══════════════════════════════════════════════════════════════
class FirmwareVersionChecker {
  FirmwareVersionChecker._();

  /// TODO(后续闭环)：填入真实版本号查询指令字节后实现本方法。
  ///
  /// 返回设备上报的固件版本字符串（如 "V1.1.1"）；
  /// 查询失败/超时返回 null。
  ///
  /// 未实现前调用会抛 [UnimplementedError]，调用方应先判
  /// [isSupported] 再决定是否走版本比对分支。
  static Future<String?> queryVersion(BluetoothDevice device) async {
    throw UnimplementedError(
        '版本号查询指令尚未从设备端协议确认，待后续闭环任务实现');
  }

  /// 版本号查询指令是否已可用（未实现前恒为 false）。
  static bool get isSupported => false;

  /// 比较两个版本号是否不同（升级成功的判定条件）。
  ///
  /// 简单实现：字符串不相等即认为版本变化；若设备上报格式带
  /// 前后缀（如 "V1.1.1_build2"），后续可提取纯版本段再比。
  static bool isVersionChanged(String? before, String? after) {
    if (before == null || after == null) return false;
    return before.trim() != after.trim();
  }
}
