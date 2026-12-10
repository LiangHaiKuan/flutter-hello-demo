/// 产品系列定义 —— 整个 App 的系列架构扩展点。
///
/// ═════════════════════════════════════════════════════════════════
/// 各系列的**唯一区别是「怎么找到/认出设备」**（广播包过滤策略）；
/// 连上之后 OTA 流程完全一致（查版本 → 传固件 → 等重启 → 回连 → 震动确认），
/// 由 `OtaRunner` 统一实现。
///
/// 工作页统一是 5 个容器：
///   ① 选择固件  ② 扫码输入 SM 码  ③ 数据记录  ④ 升级配置  ⑤ 注意事项
/// 「通用系列」少了 ②，多一个「蓝牙列表」容器（无 SM 码，靠扫描勾选）。
///
/// **新增一个 SN 类系列的固定步骤**：
/// 1. 在 [kProductSeriesList] 里加条目，`workKind: snBatch`、`filterReady: false`；
/// 2. 分析该系列广播包，写解析器（参考 `lib/ble/sn_parser.dart`）；
/// 3. 在 `OtaRunner._isTargetDevice` 里按系列接上新的匹配逻辑；
/// 4. 把 `filterReady` 改成 true。
///
/// 数据记录自动按 `id` 隔离（`RecordStore(seriesId: …)`）。
/// ═════════════════════════════════════════════════════════════════
library;

/// 工作页类型（决定进入哪个界面）。
enum SeriesWorkKind {
  /// 扫码输入 SM 码 → 按广播过滤找设备（自营SN码系列 / R4-5 / T11 / T15）。
  snBatch,

  /// 通用系列：没有 SM 码，扫描列出附近设备，人工勾选后升级（按 MAC 直连）。
  generic,

  /// R4-7 特殊模块：按蓝牙名称扫描，**独立实现、暂不改动**（协议特殊）。
  specialR47,
}

class ProductSeries {
  const ProductSeries({
    required this.id,
    required this.displayName,
    required this.description,
    required this.workKind,
    this.filterReady = true,
    this.pageTitle,
    this.connectMode = SeriesConnectMode.snBroadcast,
    this.motorFeedback = MotorFeedbackMode.legacyEcho,
    this.supportsInfo93Switch = false,
    this.defaultUseInfo93 = true,
  });

  /// 系列标识（数据记录目录名、日志前缀等使用，勿用中文）。
  final String id;

  /// 界面显示名。
  final String displayName;

  /// 选择页上的一句话说明。
  final String description;

  /// 工作页类型。
  final SeriesWorkKind workKind;

  /// 广播包过滤是否已适配。
  ///
  /// false = 界面照常显示（可以进去看/配），但「② 扫码输入」显示「占坑使用」，
  /// 扫进来的码没有匹配逻辑，不能真的开始升级。
  final bool filterReady;

  /// 工作页 AppBar 标题。为空时用「$displayName 批量OTA升级工具」。
  final String? pageTitle;

  /// 扫码后怎么找到目标设备（见 [SeriesConnectMode]）。
  final SeriesConnectMode connectMode;

  /// 升级成功后的「马达震动」指令采用哪套协议（见 [MotorFeedbackMode]）。
  ///
  /// 默认沿用产测协议遗留的错误指令（原样回显即算成功），
  /// C3 工牌用 2026-12 确认的正确指令（状态帧回包）。
  final MotorFeedbackMode motorFeedback;

  /// ④ 升级配置里是否显示「使用错位 0x93 指令获取版本号和其他内容」复选框。
  ///
  /// 只有已适配 0x93 / 0x17 两条版本查询指令的系列才显示
  /// （自营SN码系列、C3工牌）；其它系列保持原有行为，界面不变。
  final bool supportsInfo93Switch;

  /// 上述复选框的默认值。
  ///
  /// - 自营SN码系列：true（目前仍在大量使用 0x93 错位指令，它回复内容多）；
  /// - C3工牌：false（以后不再移植 0x93 错位指令，默认用 `FF 55 AA 00 17`）。
  final bool defaultUseInfo93;

  /// 选择页上的状态标签。
  String get statusLabel => switch (workKind) {
        SeriesWorkKind.generic => '通用',
        SeriesWorkKind.specialR47 => '特殊',
        SeriesWorkKind.snBatch => filterReady ? '可用' : '占坑',
      };

  bool get available => workKind != SeriesWorkKind.snBatch || filterReady;
}

/// 扫码 → 连接设备的匹配方式（各系列**唯一**的差异点）。
enum SeriesConnectMode {
  /// 按广播 manufacturerData 里的 SN 匹配（自营SN码系列 A4 等的原有方式）。
  snBroadcast,

  /// 按蓝牙名称前缀匹配：输入的三种形式（InnAIO-尾号 / SM前缀+尾号 / 纯尾号）
  /// 归一化出尾号，连接蓝牙名称 = 固定前缀 + 尾号（T11：InnAIO-），
  /// 数据记录 / 黑白名单用完整 SM 码 = SM前缀 + 尾号（前缀可在 ④ 配置）。
  bleNamePrefix,

  /// 蓝牙名称精确匹配：SM 码本身就是蓝牙广播名（C3 工牌，如
  /// `ZEEKR20260101800009`），原样直接连接，记录 / 黑白名单也用原码。
  bleNameExact,
}

/// 升级成功后「马达持续震动」指令的协议版本。
///
/// - [legacyEcho]：产测协议一直沿用的**错误**指令
///   `FF 55 AA 02 90 01 00`，设备原样回传同一串。固件通信协议不改，
///   错将错就错，能回包即判成功（自营SN码系列 / T11 等在用）。
/// - [c3VibrateAck]：C3 工牌的**正确**指令 `FF 55 AA 01 90 01`，
///   设备震动后回状态帧 `FF 55 AA 01 90 00 FF 55 AA 00 2F`，
///   收到该状态帧才判成功。
enum MotorFeedbackMode {
  legacyEcho,
  c3VibrateAck,
}

/// 全部产品系列（选择页按此列表渲染）。顺序即展示顺序。
///
/// 排序原则：实际在用的系列排前面，占坑（filterReady=false）排最后。
const List<ProductSeries> kProductSeriesList = <ProductSeries>[
  ProductSeries(
    id: 'A4',
    displayName: '自营SN码系列',
    pageTitle: '自营系列批量OTA升级工具',
    description: 'A4 / A4Pro / A4Plus / R4-6 / D1 · 扫码枪输入 SM 码',
    workKind: SeriesWorkKind.snBatch,
    // 自营系列：0x93 错位指令与 0x17 正确指令都已支持，默认继续用 0x93
    // （回复内容多：MAC/SN/电量/TF/版本等），④ 里可切换成 0x17。
    supportsInfo93Switch: true,
    defaultUseInfo93: true,
  ),
  ProductSeries(
    id: 'T11',
    displayName: 'T11 系列',
    pageTitle: 'T11系列批量OTA升级工具',
    description: 'T11 · 按蓝牙名称 InnAIO-尾号 连接 · 扫码输入 SM 码',
    workKind: SeriesWorkKind.snBatch,
    connectMode: SeriesConnectMode.bleNamePrefix,
  ),
  ProductSeries(
    id: 'C3',
    displayName: 'C3工牌系列',
    pageTitle: 'C3工牌系列批量OTA升级工具',
    description: 'C3 工牌 · SM码即蓝牙名（如 ZEEKR20260101800009）原样连接',
    workKind: SeriesWorkKind.snBatch,
    connectMode: SeriesConnectMode.bleNameExact,
    motorFeedback: MotorFeedbackMode.c3VibrateAck,
    // C3：以后不再移植 0x93 错位指令，默认用 0x17 正确指令查版本；
    // ④ 里可手动勾回 0x93（若个别固件仍带这条指令）。
    supportsInfo93Switch: true,
    defaultUseInfo93: false,
  ),
  ProductSeries(
    id: 'R4_7',
    displayName: 'R4-7 系列',
    description: '特殊模块 · 按蓝牙名称扫描（如 WeCom Note）',
    workKind: SeriesWorkKind.specialR47,
  ),
  ProductSeries(
    id: 'GENERIC',
    displayName: '通用系列',
    description: '无 SM 码：扫描附近设备，勾选后按 MAC 升级',
    workKind: SeriesWorkKind.generic,
  ),
  ProductSeries(
    id: 'R4_5',
    displayName: 'R4-5 系列',
    description: '界面已就绪，广播包过滤待适配（② 占坑）',
    workKind: SeriesWorkKind.snBatch,
    filterReady: false,
  ),
  ProductSeries(
    id: 'T15',
    displayName: 'T15 系列',
    description: '界面已就绪，广播包过滤待适配（② 占坑）',
    workKind: SeriesWorkKind.snBatch,
    filterReady: false,
  ),
];
