/// 名称前缀匹配系列（T11）的输入归一化。
///
/// T11 的设备身份规则：
/// - 蓝牙广播名称 = 固定前缀 `InnAIO-` + 尾号（如 `InnAIO-35E6A6`）；
/// - 完整 SM 码 = SM码前缀（④ 配置，默认 `C2010B`）+ 尾号（如 `C2010B35E6A6`）。
///
/// ② 容器文本框里下面三种形式**指同一台设备**，统一归一化出「尾号」：
/// - `InnAIO-35E6A6`（完整蓝牙名）
/// - `C2010B35E6A6`（完整 SM 码）
/// - `35E6A6`（纯尾号）
///
/// 连接按蓝牙名称匹配（OtaRunner.matchByName），记录/黑白名单用完整 SM 码。
class T11Naming {
  T11Naming._();

  /// 蓝牙名称固定前缀（写死，唯一变化的是后面的尾号）。
  static const String blePrefix = 'InnAIO-';

  /// 从任意一种输入形式提取尾号。
  ///
  /// 返回 null 表示识别不了（空串 / 去掉前缀后为空）。
  static String? extractTail(String token, String smPrefix) {
    var t = token.trim();
    if (t.isEmpty) return null;
    final upper = t.toUpperCase();
    if (upper.startsWith(blePrefix.toUpperCase())) {
      t = t.substring(blePrefix.length);
    } else if (smPrefix.isNotEmpty &&
        upper.startsWith(smPrefix.toUpperCase())) {
      t = t.substring(smPrefix.length);
    }
    // 不认识前缀就当纯尾号处理
    t = t.trim();
    if (t.isEmpty) return null;
    return t;
  }

  /// 尾号 → 蓝牙广播名称（连接目标）。
  static String bleName(String tail) => '$blePrefix$tail';

  /// 尾号 → 完整 SM 码（数据记录 / 黑白名单用）。
  static String fullSm(String tail, String smPrefix) => '$smPrefix$tail';
}
