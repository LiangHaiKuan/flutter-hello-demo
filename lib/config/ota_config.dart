import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../util/a4_log.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 产线升级配置（可扩展 + 自动持久化）
///
/// 设计目标：**新增一项配置只改 3 处**，别的地方全自动生效——
///   1. 在 [kDefaults] 里加一条默认值（key → 值）；
///   2. 在本类加 getter / setter（setter 内部调 [_set]）；
///   3. 在 `lib/ui/config_card.dart` 的配置项列表里加一行控件。
/// 持久化（config.json）、默认值、界面容器自动撑高，全部由这三处驱动。
///
/// 存放位置：`<应用文档目录>/A4OTA/config.json`（与本机数据表同目录，
/// 卸载 App 才会清空）。
/// ═══════════════════════════════════════════════════════════════════
class OtaConfig extends ChangeNotifier {
  // ---- 配置项 key（持久化用，**不要改名**，改名等于丢历史配置）----

  /// 升级前后版本对比。
  static const String kCompareVersion = 'compareVersion';

  /// 结果语音播报。
  static const String kVoiceEnabled = 'voiceEnabled';

  /// 纯测试模式（只验证 bin 有没有完整下发，其它一律不管）。
  static const String kTestMode = 'testMode';

  /// 通用系列：蓝牙名称过滤（空 = 不过滤名称）。
  static const String kGenericName = 'genericName';

  /// 通用系列：信号强度下限（dBm，-100 ~ -20）。
  static const String kGenericMinRssi = 'genericMinRssi';

  /// 通用系列：设备数量上限。
  static const String kGenericMaxCount = 'genericMaxCount';

  /// 名称前缀匹配系列（T11）：完整 SM 码的前缀（记录/黑白名单用）。
  /// 蓝牙名称前缀 InnAIO- 固定写死在代码里，不做成配置。
  static const String kSmPrefix = 'smPrefix';

  /// 版本号查询方式：true = 用 0x93 错位指令（回复内容多，含 MAC/SN/电量/TF）；
  /// false = 用 `FF 55 AA 00 17` 正确指令（只回版本号，其它字段留空）。
  ///
  /// 全局默认 true（自营SN码系列），C3工牌通过 [OtaConfig.seriesDefaults]
  /// 单独改成 false —— 见 `ProductSeries.defaultUseInfo93`。
  static const String kUseInfo93 = 'useInfo93';

  /// 全部配置项的默认值（首次运行 / 文件缺失 / 字段缺失时使用）。
  static const Map<String, Object> kDefaults = {
    // 勾选：升级后版本必须与升级前不同，才算成功。
    kCompareVersion: true,
    // 每台结束播报「成功/失败」，全部结束播报「全部OTA结束」。
    kVoiceEnabled: true,
    // 纯测试：默认关（危险开关，必须人工二次确认才打开）。
    kTestMode: false,
    // 通用系列默认不按名称过滤（空字符串 = 附近所有设备都列出来）。
    kGenericName: '',
    // 默认只显示 -60 dBm 以上的设备（约 1~3 米内）。
    kGenericMinRssi: -60,
    kGenericMaxCount: 6,
    // T11 完整 SM 码前缀：C2010B35E6A6 中的 C2010B。后续换前缀改这里默认值
    // 或直接在 ④ 升级配置里改，不用动代码。
    kSmPrefix: 'C2010B',
    // 版本查询方式默认用 0x93（错位指令，内容多）。C3 工牌在构造时覆盖为 false。
    kUseInfo93: true,
  };

  /// 系列级默认值覆盖（如 C3 的 kUseInfo93 = false）。
  final Map<String, Object> seriesDefaults;

  /// 取某个配置项的默认值：系列覆盖优先，其次全局默认。
  Object? _defaultOf(String key) => seriesDefaults[key] ?? kDefaults[key];

  final Map<String, Object?> _values = Map<String, Object?>.from(kDefaults);

  bool _loaded = false;
  bool get loaded => _loaded;

  // -------------------- 配置项（新增配置项从这里往下加）--------------------

  /// 前后版本对比。true = 版本不变判失败；false = 不比对但照样记录。
  bool get compareVersion =>
      _values[kCompareVersion] as bool? ?? (kDefaults[kCompareVersion] as bool);

  set compareVersion(bool v) => _set(kCompareVersion, v);

  /// 结果语音播报总开关。
  bool get voiceEnabled =>
      _values[kVoiceEnabled] as bool? ?? (kDefaults[kVoiceEnabled] as bool);

  set voiceEnabled(bool v) => _set(kVoiceEnabled, v);

  /// 纯测试模式。
  ///
  /// true = 只把 bin 完整下发就算这台完成；不等重启、不回连、不比对版本、
  /// 不下载「震动」成功指令。产线上只用于验证固件包本身能不能被设备收下。
  bool get testMode =>
      _values[kTestMode] as bool? ?? (kDefaults[kTestMode] as bool);

  set testMode(bool v) => _set(kTestMode, v);

  /// 通用系列：蓝牙名称过滤（包含匹配，忽略大小写；空 = 不过滤）。
  String get genericName =>
      _values[kGenericName] as String? ?? (kDefaults[kGenericName] as String);

  set genericName(String v) => _set(kGenericName, v);

  /// 通用系列：信号强度下限（dBm）。
  int get genericMinRssi =>
      _values[kGenericMinRssi] as int? ?? (kDefaults[kGenericMinRssi] as int);

  set genericMinRssi(int v) => _set(kGenericMinRssi, v.clamp(-100, -20));

  /// 通用系列：设备数量上限。
  int get genericMaxCount =>
      _values[kGenericMaxCount] as int? ??
      (kDefaults[kGenericMaxCount] as int);

  set genericMaxCount(int v) =>
      _set(kGenericMaxCount, v < 1 ? 1 : v);

  /// 名称前缀匹配系列（T11）：完整 SM 码前缀。
  /// 空字符串 = 不加前缀（记录里就是纯尾号）。
  String get smPrefix =>
      _values[kSmPrefix] as String? ?? (kDefaults[kSmPrefix] as String);

  set smPrefix(String v) => _set(kSmPrefix, v.trim());

  /// 是否用 0x93 错位指令查询版本号与设备信息。
  ///
  /// - true ：0x93（回复内容多：MAC / SN / 电量 / TF / 版本 ...）；
  /// - false：`FF 55 AA 00 17`（正确指令，只回版本号，其它字段记录留空）。
  bool get useInfo93 {
    final v = _values[kUseInfo93];
    if (v is bool) return v;
    final def = _defaultOf(kUseInfo93);
    return def is bool ? def : true;
  }

  set useInfo93(bool v) => _set(kUseInfo93, v);

  // -------------------- 读写 --------------------

  /// 所属系列（决定配置文件名，实现各系列参数互相隔离）。
  final String seriesId;

  OtaConfig({
    this.seriesId = 'A4',
    this.seriesDefaults = const {},
  }) {
    // 系列级默认值先落到 _values，文件缺失/字段缺失时即为该系列的默认行为。
    _values.addAll(seriesDefaults);
  }

  File? _cacheFile;

  Future<File> _configFile() async {
    if (_cacheFile != null) return _cacheFile!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}A4OTA');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    // A4（自营SN码系列）沿用历史文件名 config.json，老用户配置不丢；
    // 其它系列各自 config_<id>.json，互不影响。
    final name = seriesId == 'A4' ? 'config.json' : 'config_$seriesId.json';
    _cacheFile = File('${dir.path}${Platform.pathSeparator}$name');
    return _cacheFile!;
  }

  /// App 启动时调用：读取上次的配置（首次运行用默认值）。
  Future<void> load() async {
    if (_loaded) return;
    try {
      final f = await _configFile();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString());
        if (data is Map) {
          data.forEach((k, v) {
            // 只接受「已知 key + 同类型」的值，脏数据自动忽略
            if (k is String && _defaultOf(k) != null) {
              final def = _defaultOf(k);
              if (def is bool && v is bool) {
                _values[k] = v;
              } else if (def is int && v is num) {
                _values[k] = v.toInt();
              } else if (def is String && v is String) {
                _values[k] = v;
              }
            }
          });
        }
      }
    } catch (e) {
      A4Log.stage('⚠️ 读取配置失败，已使用默认值: $e');
    }
    _loaded = true;
    notifyListeners();
  }

  /// 落盘（内部调用，UI 不需要等它）。
  Future<void> save() async {
    try {
      final f = await _configFile();
      await f.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'app': 'A4_Batch_OTA',
          'savedAt': DateTime.now().toIso8601String(),
          'values': _values,
        }),
        flush: true,
      );
    } catch (e) {
      A4Log.stage('⚠️ 保存配置失败: $e');
    }
  }

  void _set(String key, Object? value) {
    if (_values[key] == value) return;
    _values[key] = value;
    notifyListeners();
    unawaited(save()); // 不阻塞界面
  }
}
