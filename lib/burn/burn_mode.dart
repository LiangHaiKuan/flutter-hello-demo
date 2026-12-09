/// 三种烧录入口。
enum BurnMode {
  /// 单个号码烧录：手工/扫码输入一个 SN，自己拼包发。
  single,

  /// 表格烧录（SN）：从表格 B 列取 SM 码，自己拼包发。
  tableSn,

  /// 表格烧录（HEX）：从表格 D 列取已经组装好的整包，直接发。
  tableHex;

  String get label => switch (this) {
        BurnMode.single => '单个号码烧录',
        BurnMode.tableSn => '表格烧录（SN）',
        BurnMode.tableHex => '表格烧录（HEX）',
      };

  /// 列表/弹窗里的短标题。
  String get shortLabel => switch (this) {
        BurnMode.single => '单个号码',
        BurnMode.tableSn => '表格 SN',
        BurnMode.tableHex => '表格 HEX',
      };

  /// 一句话说明（放按钮下面）。
  String get hint => switch (this) {
        BurnMode.single => '输入 SN → 固定头 + SN 的 ASCII 拼成一包发下去',
        BurnMode.tableSn => '表格取 SM 码列 → 自己拼包发',
        BurnMode.tableHex => '表格取 HEX 列 → 表格里已组装好，直接发',
      };

  /// 是否需要表格。
  bool get needsTable => this != BurnMode.single;
}
