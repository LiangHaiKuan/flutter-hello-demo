/// 烧录入口。
///
/// 每个系列从 [SeriesSpec.entries] 里挑自己要的那几个：
///   自营：single / tableSn / tableHex
///   T11 ：tableRaw / lookup（照旧 uni app）
enum BurnMode {
  /// 单个号码烧录：手工/扫码输入一个 SN，自己拼包发（自营）。
  single,

  /// 表格烧录（SN）：从表格 SM 码列取码，自己拼包发（自营）。
  tableSn,

  /// 表格烧录（HEX）：从表格 HEX 列取已经组装好的整包，直接发（自营）。
  tableHex,

  /// 表格烧录（原版）：列表显示码列，发 payload 列现成的整包（T11）。
  tableRaw,

  /// 扫码输入：输入码片段 → 查表唯一匹配 → 发该行的整包（T11）。
  lookup;

  String get label => switch (this) {
        BurnMode.single => '单个号码烧录',
        BurnMode.tableSn => '表格烧录（SN）',
        BurnMode.tableHex => '表格烧录（HEX）',
        BurnMode.tableRaw => '表格烧录',
        BurnMode.lookup => '扫码输入',
      };

  /// 列表/弹窗里的短标题。
  String get shortLabel => switch (this) {
        BurnMode.single => '单个号码',
        BurnMode.tableSn => '表格 SN',
        BurnMode.tableHex => '表格 HEX',
        BurnMode.tableRaw => '表格烧录',
        BurnMode.lookup => '扫码输入',
      };

  /// 一句话说明（放按钮下面）。
  String get hint => switch (this) {
        BurnMode.single => '输入 SN → 固定头 + SN 的 ASCII 拼成一包发下去',
        BurnMode.tableSn => '表格取 SM 码列 → 自己拼包发',
        BurnMode.tableHex => '表格取 HEX 列 → 表格里已组装好，直接发',
        BurnMode.tableRaw => '表格取现成的整包列 → 原样发（照旧 App）',
        BurnMode.lookup => '输入码片段查表 → 找到唯一一行就发它',
      };

  /// 是否需要表格。
  bool get needsTable => this != BurnMode.single;

  /// 是不是「表格里已经有整包、直接发」的模式。
  bool get sendsRawPayload =>
      this == BurnMode.tableHex || this == BurnMode.tableRaw;
}
