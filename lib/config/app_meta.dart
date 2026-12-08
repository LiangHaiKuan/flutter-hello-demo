/// ═══════════════════════════════════════════════════════════════════
/// App 版本信息 + 更新记录（选择产品系列页最底部展示）。
///
/// **发版时两处必须一起改**：
///   1. 本文件 [kAppVersionName] / [kAppVersionCode]；
///   2. `pubspec.yaml` 的 `version:`（格式 `版本名+版本号`）。
/// 版本号（versionCode）每次必须 +1，否则 Android 会拒绝覆盖安装，
/// 现场就得先卸载旧版——数据全丢，所以务必只加不减。
/// ═══════════════════════════════════════════════════════════════════
library;

/// 显示用的版本名（与 pubspec 的 `version:` 前半段一致）。
const String kAppVersionName = '1.3.0';

/// Android versionCode（与 pubspec 的 `version:` 后半段一致）。
const int kAppVersionCode = 5;

/// App 名称（界面标题用）。
const String kAppName = '蓝牙批量下发指令';

/// 各版本更新内容（**新版在最前面**）。
const List<AppRelease> kAppReleases = <AppRelease>[
  AppRelease(
    version: '1.3.0',
    code: 5,
    date: '2026-12-08',
    items: <String>[
      '指令容器标题行新增「名称」输入框（可选）：在「指令 N」和删除按钮中间，'
          '如 开机 / 读版本 / 解锁，留空就只显示序号',
      '指令名称会显示在数据记录的「指令明细」里，如 1)【开机】发 XX 收 YY ✔',
      '配置二维码把指令名称一起编码；扫码导入时名称原样恢复',
      '导入兼容：只有 8 段的老写法（没有名称）照样能导入，名称留空',
    ],
  ),
  AppRelease(
    version: '1.2.0',
    code: 4,
    date: '2026-12-08',
    items: <String>[
      '安装包从 167 MB 压到 release + 拆 ABI：arm64 单包约 20~30 MB',
      '改为 release 正式构建：JIT 引擎 / 调试符号 / 未压缩资源全部去掉',
      '固定发布签名（不再是每次 CI 随机 debug 密钥），以后升级可直接覆盖安装',
      '首次装本版需先卸载旧的 debug 版一次（签名变了，之后永不再需要）',
    ],
  ),
  AppRelease(
    version: '1.1.1',
    code: 3,
    date: '2026-12-03',
    items: <String>[
      'App 图标：蓝底白字「下发 / 指令」两行（替换安卓默认图标）',
      '不勾校验也记录设备真实回包：指令明细里照样有「收 XXX」',
      '扫码配置新增黑白名单：黑名单拦截 / 白名单只放行，支持 TXT 导入，按系列隔离',
      '扫码输入卡片加「扫码配置」入口，黑白名单启用后卡片上有提示',
    ],
  ),
  AppRelease(
    version: '1.1.0',
    code: 2,
    date: '2026-12-03',
    items: <String>[
      '16 进制指令支持连续输入：FF55AA001D 与 FF 55 AA 00 1D 完全等效',
      '蓝牙参数去掉「第 X 行」说明文字，界面更紧凑',
      '数据记录新增「指令明细」列：每条指令发了什么、收到什么、是否通过',
      '通用系列改为扫描勾选式：① 升级配置 ② 蓝牙列表（按名称 + 信号圈定设备）',
      'R4-7 归入占坑系列，由通用系列统一处理',
      '修复「调整上限」弹窗导致的红屏崩溃',
    ],
  ),
  AppRelease(
    version: '1.0.0',
    code: 1,
    date: '2026-12-03',
    items: <String>[
      '首版：多系列选型、扫码输入、逐台连接订阅特征、逐条下发校验、自动断开',
      '蓝牙参数 6 行 + 指令容器 6 行，支持配置二维码分享',
      '数据记录表格 + CSV 导出，按系列隔离存储',
    ],
  ),
];

/// 一个版本的更新记录。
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
