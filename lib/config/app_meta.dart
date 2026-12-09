/// ═══════════════════════════════════════════════════════════════════
/// App 版本信息 + 更新记录。
///
/// **发版时两处必须一起改**：
///   1. 本文件 [kAppVersionName] / [kAppVersionCode]；
///   2. `pubspec.yaml` 的 `version:`（格式 `版本名+版本号`）。
/// 版本号每次 +1，否则 Android 拒绝覆盖安装。
/// ═══════════════════════════════════════════════════════════════════
library;

const String kAppVersionName = '1.3.0';
const int kAppVersionCode = 4;

/// App 名称（界面标题用）。
const String kAppName = 'SN烧录';

/// 各版本更新内容（新版在最前面）。
const List<AppRelease> kAppReleases = <AppRelease>[
  AppRelease(
    version: '1.3.0',
    code: 4,
    date: '2026-12-09',
    items: <String>[
      '烧录记录按系列分开：自营和 T11 各记各的，互不串（清空也只清本系列）',
      '同一系列内 SN / HEX 共享进度：SN 烧了第 10 行，切到 HEX 也落在第 11 行',
      '表格列表定位更顺手：待烧那行排在第 4 行，上面 3 行是刚烧过的',
      '去掉 2 楼「列体检」那一大段，只保留列配置里的一行计数',
      '蓝牙搜索每个设备加「试连」小按钮：连上马上断开，用来认是哪台设备',
      '扫码个数默认改成 1（扫一个就走）',
    ],
  ),
  AppRelease(
    version: '1.2.0',
    code: 3,
    date: '2026-12-09',
    items: <String>[
      '修复导入 .xlsx 生产表格后「D 列 / B 列没数据」：现在直接解析 Excel（不再是只认 CSV）',
      '修复「表格烧录(SN)」连上设备后白屏：码里混进非 ASCII 字符不再让界面崩',
      '表格支持 .xlsx / .csv；旧版 .xls 会明确提示另存为 .xlsx',
      '2 楼显示列体检：A~L 每列到底有多少行数据，一眼看出列号配错没',
      '4 楼表头显示「取 X 列 · 共 N 行 · 该列有 M 行数据」，列全空时直接告诉你改哪一列',
      '表格烧录续烧：上次烧到第 10 行，下次连上直接从第 11 行开始（两系列都适用）',
      '从烧录界面返回时先断开蓝牙再退出（点返回 / 系统返回都一样）',
      '界面出错不再是一片灰屏，会显示具体原因（方便现场截图排查）',
    ],
  ),
  AppRelease(
    version: '1.1.0',
    code: 2,
    date: '2026-12-09',
    items: <String>[
      '两个系列彻底独立：配置 / 表格 / 记录 / 协议各存各的，互不影响',
      '自营系列默认搜索不过滤名称（附近设备全列出），与 T11 无任何关联',
      'T11 系列按旧版 App 1:1 复刻协议：回包 111111/000000、20 字节分包、60ms 间隔、最少等 800ms、超时 15s',
      'T11 系列两个入口：表格烧录（发现成整包列）/ 扫码输入（查表后发）',
      '修复安卓 12+ 莫名报「缺少定位权限」：12+ 只要附近设备权限，11 及以下才要定位',
      '安卓 11 及以下若系统定位开关是关的，直接提示（否则扫描结果一直为空）',
      '「服务与特征」和「高级指令」合并成一张「服务与指令」卡片',
      '界面重排：系列头卡 + 大入口卡，容器统一圆角',
    ],
  ),
  AppRelease(
    version: '1.0.0',
    code: 1,
    date: '2026-12-09',
    items: <String>[
      '首版：从「设备工具基座」拉出的 SN 烧录分支',
      '一楼选系列：自营系列 / T11 系列可用，其余系列占坑待开发',
      '自营系列三种烧录入口：单个号码烧录 / 表格烧录(SN) / 表格烧录(HEX)',
      'SN 烧录自动拼包：固定头 FF55AA10F4 + SN 的 ASCII，表格 HEX 烧录直接发',
      '烧录成功自动补发结束指令 FF55AA02900100，断开并回搜索页',
      '一张表格两套列配置：SM 码默认 B 列，HEX 默认 D 列',
      '表格烧录记住上次烧到的行；已烧过的行标灰不可重复烧',
    ],
  ),
];

class AppRelease {
  const AppRelease({
    required this.version,
    required this.code,
    required this.date,
    required this.items,
  });

  final String version;
  final int code;
  final String date;
  final List<String> items;

  String get versionLine => 'v$version（build $code）· $date';
}
