/// 产品系列定义 —— 整个 App 的系列架构扩展点。
///
/// ═════════════════════════════════════════════════════════════════
/// 各系列**唯一**的区别是「怎么找到并认出目标设备」（广播过滤 / 连接策略）；
/// 连上之后流程完全一致：
///   发现服务 → 订阅通知特征 → 逐条下发指令（校验）→ 主动断开 → 下一台。
/// 由 `DeviceSender` 统一实现。
///
/// 每个系列还有**自己独立的一套蓝牙参数**（服务 UUID / 写特征 / 通知特征 /
/// 指令列表），存在 `<系列id>SEND/btparam.json`，互不干扰。
///
/// 工作页统一是 3 个容器：
///   ① 扫码输入（一台一行）② 数据记录 ③ 蓝牙参数
///
/// **新增一个系列的固定步骤**：
/// 1. 在 [kProductSeriesList] 里加条目，选一个 [SeriesConnectMode]；
/// 2. 如果广播格式特殊，在 `DeviceSender._isTarget` 里加分支；
/// 3. `filterReady` 改成 true，即可开始下发。
/// ═════════════════════════════════════════════════════════════════
library;

/// 扫码输入 → 连接设备的匹配方式（各系列**唯一**的差异点）。
enum SeriesConnectMode {
  /// 按广播 manufacturerData 里的 SN 匹配（自营SN码系列 A4 等原有方式）。
  snBroadcast,

  /// 按蓝牙名称前缀匹配：输入的三种形式（InnAIO-尾号 / SM前缀+尾号 / 纯尾号）
  /// 归一化出尾号，连接蓝牙名称 = 固定前缀 + 尾号（T11：InnAIO-），
  /// 数据记录用完整 SM 码 = SM前缀 + 尾号（前缀可在蓝牙参数里配）。
  bleNamePrefix,

  /// 蓝牙名称精确匹配：输入内容就是设备蓝牙名（C3 工牌
  /// `ZEEKR20260101800009`、R4-7 的 `WeCom Note`），原样连接。
  bleNameExact,

  /// MAC 直连：输入就是设备 MAC（`AA:BB:CC:DD:EE:FF`，也认纯 12 位十六进制），
  /// 跳过扫描直接连接。通用系列 / 已知道地址的设备用这个。
  macExact,
}

class ProductSeries {
  const ProductSeries({
    required this.id,
    required this.displayName,
    required this.description,
    required this.connectMode,
    this.filterReady = true,
    this.pageTitle,
    this.defaultSmPrefix = '',
    this.useScanList = false,
  });

  /// 系列标识（数据目录名、日志前缀等使用，**勿用中文**）。
  final String id;

  /// 界面显示名。
  final String displayName;

  /// 选择页上的一句话说明（写清「扫码内容是什么」）。
  final String description;

  /// 扫码后怎么找到目标设备（见 [SeriesConnectMode]）。
  final SeriesConnectMode connectMode;

  /// 连接策略是否已适配。
  ///
  /// false = 界面照常能进、参数能配，但底部「开始批量下发」是灰的
  /// （避免每台都扫描超时白跑）。
  final bool filterReady;

  /// 工作页 AppBar 标题。为空时用「$displayName 批量下发指令」。
  final String? pageTitle;

  /// 记录/黑白名单用的 SM 码前缀（仅 [SeriesConnectMode.bleNamePrefix] 有意义）。
  final String defaultSmPrefix;

  /// 工作页是否用「扫描勾选式」而不是「扫码输入式」。
  ///
  /// true（通用系列）：① 升级配置 ② 蓝牙列表 ③ 数据记录 ④ 蓝牙参数
  ///   —— 没有 SM 码，靠蓝牙名称 + 信号强度圈定设备，勾选后一键下发；
  /// false（有码系列）：① 扫码输入 ② 数据记录 ③ 蓝牙参数
  final bool useScanList;

  /// 选择页上的状态标签。
  String get statusLabel => filterReady ? '可用' : '占坑';

  bool get available => filterReady;

  /// 扫码输入框的提示文案。
  String get scanHint {
    switch (connectMode) {
      case SeriesConnectMode.snBroadcast:
        return '一行一个 SN（数字/字母均可），例如：\n'
            '8691234567890123\n'
            'A4X-2026-0001';
      case SeriesConnectMode.bleNamePrefix:
        return '一行一台，下面三种写法指同一台设备：\n'
            'InnAIO-35E6A6\n'
            'C2010B35E6A6\n'
            '35E6A6';
      case SeriesConnectMode.bleNameExact:
        return '一行一台，输入设备蓝牙名称（原样连接），例如：\n'
            'ZEEKR20260101800009\n'
            'WeCom Note';
      case SeriesConnectMode.macExact:
        return '一行一台，输入设备 MAC，例如：\n'
            'AA:BB:CC:DD:EE:FF\n'
            'AABBCCDDEEFF';
    }
  }
}

/// 全部产品系列（选择页按此列表渲染）。顺序即展示顺序。
///
/// 排序原则：实际在用的系列排前面，占坑（filterReady=false）排最后。
const List<ProductSeries> kProductSeriesList = <ProductSeries>[
  ProductSeries(
    id: 'A4',
    displayName: '自营SN码系列',
    pageTitle: '自营系列批量下发指令',
    description: 'A4 / A4Pro / A4Plus / R4-6 / D1 · 扫码枪输入 SM 码（按广播 SN 匹配）',
    connectMode: SeriesConnectMode.snBroadcast,
  ),
  ProductSeries(
    id: 'T11',
    displayName: 'T11 系列',
    pageTitle: 'T11系列批量下发指令',
    description: 'T11 · 按蓝牙名称 InnAIO-尾号 连接 · 扫码输入 SM 码',
    connectMode: SeriesConnectMode.bleNamePrefix,
    defaultSmPrefix: 'C2010B',
  ),
  ProductSeries(
    id: 'C3',
    displayName: 'C3工牌系列',
    pageTitle: 'C3工牌系列批量下发指令',
    description: 'C3 工牌 · SM码即蓝牙名（如 ZEEKR20260101800009）原样连接',
    connectMode: SeriesConnectMode.bleNameExact,
  ),
  ProductSeries(
    id: 'GENERIC',
    displayName: '通用系列',
    pageTitle: '通用系列批量下发指令',
    description: '没有 SM 码的设备：扫描 → 按名称/信号圈定 → 勾选后一键下发',
    connectMode: SeriesConnectMode.macExact,
    useScanList: true,
  ),
  ProductSeries(
    id: 'R4_7',
    displayName: 'R4-7 系列',
    description: '连接策略待适配（界面可用，参数可配，暂不能开始）',
    connectMode: SeriesConnectMode.bleNameExact,
    filterReady: false,
  ),
  ProductSeries(
    id: 'R4_5',
    displayName: 'R4-5 系列',
    description: '连接策略待适配（界面可用，参数可配，暂不能开始）',
    connectMode: SeriesConnectMode.snBroadcast,
    filterReady: false,
  ),
  ProductSeries(
    id: 'T15',
    displayName: 'T15 系列',
    description: '连接策略待适配（界面可用，参数可配，暂不能开始）',
    connectMode: SeriesConnectMode.snBroadcast,
    filterReady: false,
  ),
];
