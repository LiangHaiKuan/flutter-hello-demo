/// ═══════════════════════════════════════════════════════════════════
/// App 版本信息 + 更新记录。
///
/// **发版时两处必须一起改**：
///   1. 本文件 [kAppVersionName] / [kAppVersionCode]；
///   2. `pubspec.yaml` 的 `version:`（格式 `版本名+版本号`）。
/// 版本号每次 +1，否则 Android 拒绝覆盖安装。
/// ═══════════════════════════════════════════════════════════════════
library;

const String kAppVersionName = '1.0.0';
const int kAppVersionCode = 1;

/// App 名称（界面标题用）。
const String kAppName = 'SN烧录';

/// 各版本更新内容（新版在最前面）。
const List<AppRelease> kAppReleases = <AppRelease>[
  AppRelease(
    version: '1.0.0',
    code: 1,
    date: '2026-12-09',
    items: <String>[
      '首版：从「设备工具基座」拉出的 SN 烧录分支',
      '一楼选系列：自营系列 / T11 系列可用，其余系列占坑待开发',
      '自营系列（T11 同款）三种烧录入口：单个号码烧录 / 表格烧录(SN) / 表格烧录(HEX)',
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
