import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'logger.dart';

/// 一个平台的接入配置。
///
/// 现场已收敛为**单一生产平台**（`http://39.108.176.89/iot/admin-api`），
/// 旧的 SIT 入口不再使用。多平台能力保留给将来：如果再次出现"一套库多套 MQTT"
/// 的部署，只需在「更多 → 平台管理」里加一条，不用改代码重新编译。
/// 下发顺序 = 列表顺序；被拒收（failed=1）说明设备不在该环境的 MQTT，
/// 这个过程设备收不到任何指令，所以"拒收后换下一个平台重发"是安全的。
class PlatformConfig {
  PlatformConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.username = AppConfig.defaultUsername,
    this.password = AppConfig.defaultPassword,
    this.tenantId = AppConfig.defaultTenantId,
    this.enabled = true,
  });

  /// 稳定唯一标识。用于持久化"某 SM 码属于哪个平台"的映射，一旦生成不再变更。
  final String id;
  String name;
  String baseUrl;
  String username;
  String password;
  String tenantId;
  bool enabled;

  String get displayName => name.trim().isEmpty ? baseUrl : name.trim();

  PlatformConfig copyWith({
    String? name,
    String? baseUrl,
    String? username,
    String? password,
    String? tenantId,
    bool? enabled,
  }) {
    return PlatformConfig(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      tenantId: tenantId ?? this.tenantId,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'username': username,
        'password': password,
        'tenantId': tenantId,
        'enabled': enabled,
      };

  factory PlatformConfig.fromJson(Map<String, dynamic> json) => PlatformConfig(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        baseUrl: json['baseUrl']?.toString() ?? '',
        username: json['username']?.toString() ?? AppConfig.defaultUsername,
        password: json['password']?.toString() ?? AppConfig.defaultPassword,
        tenantId: json['tenantId']?.toString() ?? AppConfig.defaultTenantId,
        enabled: json['enabled'] as bool? ?? true,
      );
}

/// 平台列表的持久化存储与增删改。
///
/// 后续换平台/加平台只需在 App 的「更多 → 平台管理」里添加一条，
/// 无需改代码重新编译。
class PlatformStore {
  PlatformStore._();

  static final PlatformStore instance = PlatformStore._();

  /// v2：与 v1 分开，避免老安装里残留的「旧平台 SIT」继续参与下发/查询。
  static const _prefsKey = 'c3_platforms_v2';

  /// 出厂默认：只有一个生产平台。
  ///
  /// 接口根 = 前端页面 `http://39.108.176.89/iot/iot-app/device` 所在的同一台服务器，
  /// admin-api 前缀固定。2026-12 升级后（yudao IoT 模块）实测可用：
  /// 登录、心跳、设备台账、录音、音频下载、指令下发与回执全部同构。
  static List<PlatformConfig> defaults() => [
        PlatformConfig(
          id: 'prod',
          name: '生产平台 39',
          baseUrl: 'http://39.108.176.89/iot/admin-api',
        ),
      ];

  List<PlatformConfig> platforms = [];

  List<PlatformConfig> get enabledPlatforms =>
      platforms.where((p) => p.enabled).toList();

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) {
        platforms = defaults();
        await save();
        AppLogger.instance.info('平台配置：使用默认 ${platforms.length} 个平台');
        return;
      }
      final list = jsonDecode(raw);
      if (list is! List) throw const FormatException('平台配置不是数组');
      final parsed = list
          .whereType<Map>()
          .map((e) => PlatformConfig.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.baseUrl.trim().isNotEmpty)
          .toList();
      platforms = parsed.isEmpty ? defaults() : parsed;
      AppLogger.instance.info('平台配置：已加载 ${platforms.length} 个平台');
    } catch (e) {
      AppLogger.instance.error('平台配置加载失败，回退默认：$e');
      platforms = defaults();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode(platforms.map((p) => p.toJson()).toList()),
    );
  }

  String newId() => 'p${DateTime.now().millisecondsSinceEpoch}';

  Future<void> add(PlatformConfig platform) async {
    platforms = [...platforms, platform];
    await save();
  }

  Future<void> update(PlatformConfig platform) async {
    platforms = platforms.map((p) => p.id == platform.id ? platform : p).toList();
    await save();
  }

  Future<void> remove(String id) async {
    platforms = platforms.where((p) => p.id != id).toList();
    await save();
  }

  /// 把某平台上移到优先位置。顺序即下发时的尝试顺序。
  Future<void> moveToFirst(String id) async {
    final target = platforms.where((p) => p.id == id).toList();
    if (target.isEmpty) return;
    platforms = [target.first, ...platforms.where((p) => p.id != id)];
    await save();
  }

  PlatformConfig? byId(String id) {
    for (final p in platforms) {
      if (p.id == id) return p;
    }
    return null;
  }
}
