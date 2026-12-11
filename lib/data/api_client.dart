import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config.dart';
import '../core/logger.dart';
import '../core/platform_config.dart';
import 'models.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;

  const ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// 一次指令下发的完整结果。
///
/// 多平台环境下，"下发成功"不等于"设备应答成功"：平台会在下发阶段直接拒收
/// 不在此环境的设备（`failed=1`），而这类拒收是零副作用的（设备压根没收到），
/// 所以可以安全地换另一个平台重发。
class DispatchOutcome {
  const DispatchOutcome({
    required this.data,
    required this.platformIndex,
    required this.platformName,
    required this.rejected,
    required this.tried,
    this.platformId = '',
    this.rejectReason,
    this.offline = false,
  });

  /// 平台返回的原始 data（含 success/failed 计数）。
  final Map<String, dynamic> data;

  /// 最终使用的平台索引。
  final int platformIndex;
  final String platformName;
  final String platformId;

  /// true 表示所有平台都拒收（设备不在任何已配置的环境里）。
  final bool rejected;

  /// 依次尝试过的平台显示名，用于日志与报错。
  final List<String> tried;

  /// 平台写入回执表的原文原因（如"当前设备不在线，不能下发指令"）。
  final String? rejectReason;

  /// 平台明确告知设备整体离线（不是"在别的环境"）。此时换平台重试没有意义。
  final bool offline;

  Map<String, dynamic> get raw => data;
}

/// 单平台会话：独立保存 token / 过期时间 / 登录去重，平台之间互不影响。
class _Session {
  _Session(this.cfg);

  final PlatformConfig cfg;
  final http.Client httpClient = http.Client();

  String? token;
  DateTime? expiry;
  Future<void>? loginFuture;

  bool get usable => cfg.enabled && cfg.baseUrl.trim().isNotEmpty;

  String get root {
    final b = cfg.baseUrl.trim();
    return b.endsWith('/') ? b.substring(0, b.length - 1) : b;
  }
}

class ApiClient {
  ApiClient({List<PlatformConfig>? platforms})
      : _sessions = _buildSessions(platforms);

  static List<_Session> _buildSessions(List<PlatformConfig>? platforms) {
    var list = platforms ?? PlatformStore.instance.platforms;
    if (list.isEmpty) list = PlatformStore.defaults();
    final usable = list.where((p) => p.enabled && p.baseUrl.trim().isNotEmpty).toList();
    return (usable.isEmpty ? PlatformStore.defaults() : usable)
        .map((p) => _Session(p))
        .toList();
  }

  final List<_Session> _sessions;

  /// 主平台索引：查询类请求优先走这里。平台之间共用数据库，
  /// 所以心跳、录音、回执等读取用哪套入口结果相同。
  int _primaryIndex = 0;

  /// SM 码 -> 平台 id。由标准指令的下发结果自动学习，
  /// 记住后同一批下发不必再逐个平台试。
  static const _snMapKey = 'c3_sn_platform_map_v1';
  final Map<String, String> _snPlatform = {};
  bool _snMapLoaded = false;

  List<PlatformConfig> get platforms => _sessions.map((s) => s.cfg).toList();

  int get platformCount => _sessions.length;

  String platformNameAt(int index) => _sessions[index].cfg.displayName;

  int _indexOfId(String id) {
    for (var i = 0; i < _sessions.length; i++) {
      if (_sessions[i].cfg.id == id) return i;
    }
    return -1;
  }

  Future<void> _loadSnMap() async {
    if (_snMapLoaded) return;
    _snMapLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_snMapKey);
      if (raw == null || raw.isEmpty) return;
      final value = jsonDecode(raw);
      if (value is Map) {
        value.forEach((k, v) => _snPlatform['$k'] = '$v');
      }
      AppLogger.instance.info('已加载 ${_snPlatform.length} 条 SM→平台 记忆');
    } catch (e) {
      AppLogger.instance.error('读取 SM→平台 记忆失败：$e');
    }
  }

  Future<void> _rememberPlatform(String sn, String platformId) async {
    await _loadSnMap();
    if (_snPlatform[sn] == platformId) return;
    _snPlatform[sn] = platformId;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_snMapKey, jsonEncode(_snPlatform));
    } catch (_) {}
  }

  /// 已知该 SM 码属于哪个平台时返回平台显示名，否则 null。
  String? rememberedPlatformName(String sn) {
    final id = _snPlatform[sn];
    if (id == null) return null;
    final idx = _indexOfId(id);
    return idx >= 0 ? _sessions[idx].cfg.displayName : null;
  }

  // ---------------------------------------------------------------- 登录

  Future<void> _loginOn(int index) async {
    final s = _sessions[index];
    // 平台网关（nginx → 后端）偶发 502，重试即可恢复，不能让一次抖动
    // 直接把"登录不上"暴露给产线。
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        final response = await s.httpClient.post(
          Uri.parse('${s.root}/system/auth/login'),
          headers: {'tenant-id': s.cfg.tenantId, 'Content-Type': 'application/json'},
          body: jsonEncode({'username': s.cfg.username, 'password': s.cfg.password}),
        ).timeout(const Duration(seconds: 20));
        if (response.statusCode >= 500 && attempt < 3) {
          AppLogger.instance.error(
            '${s.cfg.displayName} 登录遇到 HTTP ${response.statusCode}，${attempt * 2} 秒后重试',
          );
          await Future<void>.delayed(Duration(seconds: attempt * 2));
          continue;
        }
        final json = _decode(response);
        if (json['code'] != 0 || json['data'] is! Map) {
          throw ApiException('平台登录失败：${json['msg'] ?? '未知错误'}');
        }
        final data = json['data'] as Map;
        s.token = data['accessToken']?.toString();
        final expires = (data['expiresTime'] as num?)?.toInt() ?? 0;
        // 平台 token 有效期约 30 分钟；提前 1 分钟刷新，避免边界过期。
        s.expiry = expires > 0
            ? DateTime.fromMillisecondsSinceEpoch(expires)
            : DateTime.now().add(const Duration(minutes: 30));
        AppLogger.instance.info('平台登录成功：${s.cfg.displayName}');
        return;
      } on TimeoutException {
        if (attempt < 3) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
          continue;
        }
        throw ApiException('${s.cfg.displayName} 登录超时，请检查手机网络');
      } on SocketException {
        if (attempt < 3) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
          continue;
        }
        throw ApiException('${s.cfg.displayName} 登录失败：网络连接失败');
      }
    }
  }

  Future<void> _ensureLoginOn(int index) async {
    final s = _sessions[index];
    final needLogin = s.token == null ||
        s.expiry == null ||
        DateTime.now().isAfter(s.expiry!.subtract(const Duration(minutes: 1)));
    if (!needLogin) return;
    // 并发请求共用同一个登录 Future，避免同时打多次登录互相覆盖 token。
    final future = s.loginFuture ??= _loginOn(index);
    try {
      await future;
    } finally {
      s.loginFuture = null;
    }
  }

  /// 登录所有平台，只要有一个成功就算成功（其余平台失败只在日志里提示）。
  Future<void> login() async {
    final errors = <String>[];
    var okCount = 0;
    for (var i = 0; i < _sessions.length; i++) {
      try {
        await _ensureLoginOn(i);
        okCount++;
      } catch (e) {
        errors.add('${_sessions[i].cfg.displayName}: $e');
      }
    }
    if (okCount == 0) {
      throw ApiException(
        _sessions.length == 1
            ? errors.first
            : '所有平台都登录失败：\n${errors.join('\n')}',
      );
    }
    await _loadSnMap();
    if (errors.isNotEmpty) {
      AppLogger.instance.error('部分平台不可用：${errors.join(' / ')}');
    }
    AppLogger.instance.info('平台就绪：$okCount/${_sessions.length}');
  }

  /// 重新登录（平台管理页改配置后调用）。
  Future<void> reloginAll() async {
    for (final s in _sessions) {
      s.token = null;
      s.expiry = null;
    }
    await login();
  }

  // ---------------------------------------------------------------- 底层请求

  Future<Map<String, dynamic>> _requestOn(
    int index,
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
    int? visitTenantId,
    bool retryAuth = true,
  }) async {
    final s = _sessions[index];
    await _ensureLoginOn(index);
    // Dart 的 Uri.queryParameters 只接受 String/Iterable<String>，
    // 传 int（如 pageNo: 1）会抛 type 'int' is not a subtype of type 'Iterable<dynamic>'。
    // 这里统一把值转成字符串，调用方可以放心传数字。
    final safeQuery = query?.map((key, value) => MapEntry(key, value?.toString()));
    final uri = Uri.parse('${s.root}$path').replace(queryParameters: safeQuery);
    final headers = <String, String>{
      'tenant-id': s.cfg.tenantId,
      'Authorization': 'Bearer ${s.token}',
      'Content-Type': 'application/json',
    };
    if (visitTenantId != null) headers['visit-tenant-id'] = '$visitTenantId';

    // 平台 nginx 偶发 502（后端重启/抖动）。查询类接口是幂等的，重试两次即可；
    // 下发类接口（POST）不能盲目重试，否则可能重复执行设备动作，交给用户手动重试。
    final attempts = method == 'GET' ? 3 : 1;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      final request = http.Request(method, uri);
      request.headers.addAll(headers);
      if (body != null) request.body = jsonEncode(body);
      try {
        final streamed = await s.httpClient.send(request).timeout(const Duration(seconds: 20));
        final response = await http.Response.fromStream(streamed);
        if (response.statusCode >= 500) {
          if (attempt < attempts) {
            AppLogger.instance.error(
              '${s.cfg.displayName} $path 遇到 HTTP ${response.statusCode}，'
              '${attempt * 2} 秒后重试',
            );
            await Future<void>.delayed(Duration(seconds: attempt * 2));
            continue;
          }
          throw ApiException(
            '平台网关异常（HTTP ${response.statusCode}），服务器暂时不可用，请稍后重试',
            statusCode: response.statusCode,
          );
        }
        final json = _decode(response);
        if ((response.statusCode == 401 || json['code'] == 401) && retryAuth) {
          s.token = null;
          await _loginOn(index);
          return await _requestOn(
            index,
            method,
            path,
            query: query,
            body: body,
            visitTenantId: visitTenantId,
            retryAuth: false,
          );
        }
        if (response.statusCode >= 400 || json['code'] != 0) {
          throw ApiException(
            '接口失败：${json['msg'] ?? 'HTTP ${response.statusCode}'}',
            statusCode: response.statusCode,
          );
        }
        return json;
      } on TimeoutException {
        if (attempt < attempts) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
          continue;
        }
        throw const ApiException('网络超时，请检查手机网络');
      } on SocketException {
        if (attempt < attempts) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
          continue;
        }
        throw const ApiException('网络连接失败，请检查手机网络');
      } on http.ClientException {
        if (attempt < attempts) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
          continue;
        }
        throw const ApiException('网络连接被中断，请检查手机网络');
      }
    }
    throw const ApiException('请求失败，请重试');
  }

  /// 幂等读请求：主平台优先，失败自动换下一个平台。
  /// 各平台共用同一个数据库，所以查询类接口用哪套入口结果一致。
  Future<Map<String, dynamic>> _requestAny(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
    int? visitTenantId,
  }) async {
    final order = <int>[
      _primaryIndex,
      for (var i = 0; i < _sessions.length; i++)
        if (i != _primaryIndex) i,
    ];
    Object? lastError;
    for (final i in order) {
      if (!_sessions[i].usable) continue;
      try {
        final json = await _requestOn(
          i,
          method,
          path,
          query: query,
          body: body,
          visitTenantId: visitTenantId,
        );
        _primaryIndex = i;
        return json;
      } catch (e) {
        lastError = e;
        AppLogger.instance.error('平台 ${_sessions[i].cfg.displayName} 请求失败：$e');
      }
    }
    throw lastError is ApiException
        ? lastError
        : ApiException('所有平台都不可用：$lastError');
  }

  Map<String, dynamic> _decode(http.Response response) {
    try {
      final value = jsonDecode(response.body);
      if (value is Map<String, dynamic>) return value;
      throw const FormatException('返回不是 JSON 对象');
    } catch (_) {
      throw ApiException('服务器返回异常：HTTP ${response.statusCode}');
    }
  }

  // ---------------------------------------------------------------- 查询

  Future<DeviceInfo> queryDevice(String sn) async {
    Map<String, dynamic> latest = {};
    Map<String, dynamic> raw = {};
    var fullHeartbeatAtMs = 0;
    try {
      final json = await _requestAny(
        'GET',
        '/iot/heartbeat-log/page',
        query: {'pageNo': 1, 'pageSize': 30, 'sn': sn},
      );
      final list = (json['data']?['list'] as List?) ?? [];
      if (list.isNotEmpty) {
        latest = Map<String, dynamic>.from(list.first as Map);
        Map<String, dynamic>? full;
        for (final item in list) {
          final row = Map<String, dynamic>.from(item as Map);
          final r = _parseRaw(row['rawPayload']);
          // 列表是按时间倒序的，第一条 002 就是最近一条完整报文。
          if (r['dataType']?.toString() == '002') {
            full = r;
            fullHeartbeatAtMs = (row['createTime'] as num?)?.toInt() ?? 0;
            break;
          }
        }
        raw = full ?? _parseRaw(latest['rawPayload']);
      }
    } catch (e) {
      // 心跳表查不到不代表设备不存在（新装设备还没上报过），继续走台账。
      AppLogger.instance.error('心跳查询失败，改用设备台账：$e');
    }

    final tenantFromHeartbeat = (latest['tenantId'] as num?)?.toInt();
    Map<String, dynamic>? ledger;
    try {
      ledger = await queryDeviceLedger(sn, tenantId: tenantFromHeartbeat);
    } catch (e) {
      AppLogger.instance.error('设备台账查询失败：$e');
    }

    if (latest.isEmpty && ledger == null) {
      throw ApiException('没有查到 SM 码 $sn 的心跳或台账记录，请确认 SN 是否属于本平台');
    }

    final deviceId =
        (latest['deviceId'] as num?)?.toInt() ?? (ledger?['id'] as num?)?.toInt() ?? 0;
    if (deviceId <= 0) {
      throw ApiException('SM 码 $sn 已找到台账，但缺少设备 ID，无法下发指令');
    }
    return DeviceInfo(
      sn: latest['sn']?.toString() ?? sn,
      deviceId: deviceId,
      deviceNo: latest['deviceNo']?.toString() ?? ledger?['deviceNo']?.toString() ?? '',
      tenantId: tenantFromHeartbeat ?? (ledger?['tenantId'] as num?)?.toInt() ?? 1,
      heartbeat: latest,
      rawPayload: raw,
      fullHeartbeatAtMs: fullHeartbeatAtMs,
      ledger: ledger ?? const {},
    );
  }

  /// 新版平台的设备台账接口：`/iot/my-device/page`。
  ///
  /// 注意它**不支持 `sn` 过滤**（传了会返回 total=0），只支持 `deviceNo`。
  /// 所以这里按页扫描、按 sn 精确匹配；133 台设备 2 页就能扫完。
  /// 台账里没有的设备要么是 UUID 未注册，要么在别的租户。
  ///
  /// 批量测试时每台都翻两页太浪费，这里按租户缓存 3 分钟。
  Future<Map<String, dynamic>?> queryDeviceLedger(
    String sn, {
    int? tenantId,
  }) async {
    final key = '${tenantId ?? 'default'}';
    final fetchedAt = _ledgerCacheAt[key];
    final expired = fetchedAt == null ||
        DateTime.now().difference(fetchedAt) > const Duration(minutes: 3);
    if (expired || _ledgerCache[key] == null) {
      _ledgerCache[key] = await _fetchLedgerPage(tenantId);
      _ledgerCacheAt[key] = DateTime.now();
    }
    for (final row in _ledgerCache[key] ?? const <Map<String, dynamic>>[]) {
      if (row['sn']?.toString() == sn) return row;
    }
    return null;
  }

  /// 按租户拉全量台账（每页 100 条，最多 5 页）。
  Future<List<Map<String, dynamic>>> _fetchLedgerPage(int? tenantId) async {
    const pageSize = 100;
    final rows = <Map<String, dynamic>>[];
    for (var page = 1; page <= 5; page++) {
      final json = await _requestAny(
        'GET',
        '/iot/my-device/page',
        query: {'pageNo': page, 'pageSize': pageSize},
        visitTenantId: tenantId,
      );
      final data = json['data'];
      if (data is! Map) break;
      final list = (data['list'] as List?) ?? [];
      for (final item in list) {
        rows.add(Map<String, dynamic>.from(item as Map));
      }
      final total = (data['total'] as num?)?.toInt() ?? 0;
      if (list.length < pageSize || page * pageSize >= total) break;
    }
    AppLogger.instance.info('设备台账已缓存 ${rows.length} 台（租户 ${tenantId ?? '-'}）');
    return rows;
  }

  /// 台账缓存（按租户）。新增设备后最多 3 分钟内可能查不到，重试一次即可。
  final Map<String, List<Map<String, dynamic>>> _ledgerCache = {};
  final Map<String, DateTime> _ledgerCacheAt = {};

  Map<String, dynamic> _parseRaw(dynamic raw) {
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String) {
      try {
        final value = jsonDecode(raw);
        if (value is Map) return Map<String, dynamic>.from(value);
      } catch (_) {}
    }
    return {};
  }

  Future<List<RecordingInfo>> queryRecordings(
    String sn, {
    required int tenantId,
    int pageSize = 30,
  }) async {
    final json = await _requestAny(
      'GET',
      '/iot/recording/slice-page',
      query: {'pageNo': 1, 'pageSize': pageSize, 'sn': sn, 'fileName': ''},
      visitTenantId: tenantId,
    );
    final list = (json['data']?['list'] as List?) ?? [];
    return list
        .map((e) => RecordingInfo.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<int> latestRecordingId(String sn, int tenantId) async {
    final list = await queryRecordings(sn, tenantId: tenantId, pageSize: 1);
    return list.isEmpty ? 0 : list.first.id;
  }

  // ---------------------------------------------------------------- 下发

  /// 下发顺序：记忆过的平台 -> 主平台 -> 其余平台。
  List<int> _dispatchOrder(String? sn) {
    final order = <int>[];
    if (sn != null && sn.isNotEmpty) {
      final remembered = _snPlatform[sn];
      if (remembered != null) {
        final idx = _indexOfId(remembered);
        if (idx >= 0) order.add(idx);
      }
    }
    if (!order.contains(_primaryIndex)) order.add(_primaryIndex);
    for (var i = 0; i < _sessions.length; i++) {
      if (!order.contains(i) && _sessions[i].usable) order.add(i);
    }
    if (order.isEmpty) order.add(0);
    return order;
  }

  /// 1 个平台的在线设备数为 0 时平台会返回 failed=1 —— 这只是"没送出去"，
  /// 不代表设备坏了，换另一个平台重发即可（拒收是零副作用的）。
  static bool isDispatchRejected(Map<String, dynamic> data) {
    final failed = (data['failed'] as num?)?.toInt() ?? 0;
    final success = (data['success'] as num?)?.toInt() ?? 0;
    return failed > 0 && success == 0;
  }

  /// 下发标准指令，自动在所有已配置平台间切换。
  ///
  /// 为什么可以放心重发：平台对"设备不在本环境"的处理是**下发阶段直接拒收**，
  /// 消息根本没进 MQTT，设备收不到任何东西。所以依次尝试不会造成重复执行。
  Future<DispatchOutcome> sendStandardCommand({
    required int deviceId,
    required String command,
    String params = '',
    int? visitTenantId,
    String? sn,
    int baselineId = 0,
  }) async {
    final order = _dispatchOrder(sn);
    final tried = <String>[];
    var lastData = <String, dynamic>{};
    var lastIndex = order.first;
    String? lastReason;
    for (final idx in order) {
      final s = _sessions[idx];
      if (!s.usable) continue;
      tried.add(s.cfg.displayName);
      lastIndex = idx;
      try {
        final json = await _requestOn(
          idx,
          'POST',
          '/iot/my-device/send-command',
          body: {'deviceIds': [deviceId], 'command': command, 'params': params},
          visitTenantId: visitTenantId,
        );
        final data = Map<String, dynamic>.from(json['data'] ?? {});
        lastData = data;
        if (!isDispatchRejected(data)) {
          AppLogger.instance.command(
            '$command | deviceId=$deviceId | 平台=${s.cfg.displayName} | '
            'success=${data['success']}',
          );
          if (sn != null && sn.isNotEmpty) {
            await _rememberPlatform(sn, s.cfg.id);
          }
          _primaryIndex = idx;
          return DispatchOutcome(
            data: data,
            platformIndex: idx,
            platformName: s.cfg.displayName,
            platformId: s.cfg.id,
            rejected: false,
            tried: tried,
          );
        }

        // 拒收：把平台写进回执表的原文原因读出来。这能区分两种完全不同的情况：
        //  a) "设备未连接当前环境的 MQTT 服务" -> 设备在别的平台，换下一个继续试；
        //  b) "当前设备不在线，不能下发指令"      -> 设备整体离线，换平台也没用，直接结束。
        // 拒收回执是【立即】写入的，所以这次多查一次几乎不增加耗时。
        String? reason;
        if (sn != null && sn.isNotEmpty) {
          reason = await _recentRejectReason(
            index: idx,
            sn: sn,
            command: command,
            visitTenantId: visitTenantId,
            baselineId: baselineId,
          );
        }
        if (reason != null) lastReason = reason;
        AppLogger.instance.command(
          '平台 ${s.cfg.displayName} 拒收 $command'
          '（${reason ?? '设备可能不在此环境'}），换下一个平台',
        );
        if (reason != null && reason.contains('不在线')) {
          AppLogger.instance.error(
            '设备整体离线，停止换平台：$command | $reason',
          );
          return DispatchOutcome(
            data: data,
            platformIndex: idx,
            platformName: s.cfg.displayName,
            platformId: s.cfg.id,
            rejected: true,
            tried: tried,
            rejectReason: reason,
            offline: true,
          );
        }
      } catch (e) {
        AppLogger.instance.error('平台 ${s.cfg.displayName} 下发异常：$e');
      }
    }
    AppLogger.instance.error(
      '所有平台都拒收 $command | deviceId=$deviceId | 已试 ${tried.join(' / ')}',
    );
    return DispatchOutcome(
      data: lastData,
      platformIndex: lastIndex,
      platformName: _sessions[lastIndex].cfg.displayName,
      platformId: _sessions[lastIndex].cfg.id,
      rejected: true,
      tried: tried,
      rejectReason: lastReason,
    );
  }

  /// 读该设备最近一次（本次下发之后）同命令回执的失败原因。
  Future<String?> _recentRejectReason({
    required int index,
    required String sn,
    required String command,
    int? visitTenantId,
    int baselineId = 0,
  }) async {
    try {
      final json = await _requestOn(
        index,
        'GET',
        '/iot/command/page',
        query: {'pageNo': 1, 'pageSize': 5, 'sn': sn},
        visitTenantId: visitTenantId,
      );
      final list = (json['data']?['list'] as List?) ?? [];
      final cutoff = DateTime.now().millisecondsSinceEpoch - 30000;
      for (final item in list) {
        final row = Map<String, dynamic>.from(item as Map);
        if (row['sn']?.toString() != sn) continue;
        if (row['command']?.toString() != command) continue;
        final id = (row['id'] as num?)?.toInt() ?? 0;
        if (baselineId > 0 && id <= baselineId) continue;
        final ct = (row['createTime'] as num?)?.toInt() ?? 0;
        if (baselineId <= 0 && ct < cutoff) continue;
        final reason = row['failReason']?.toString() ?? '';
        return reason.isEmpty ? null : reason;
      }
    } catch (_) {}
    return null;
  }

  /// 下发自定义指令（如自研 4G 协议的心跳 dataType=131）。
  ///
  /// 注意：这个接口的下发返回值**不能用来判断设备是否在环境里**
  /// （实测不在环境的设备也返回 success=1，它是异步投递）。
  /// 因此：
  ///  - 已知该 SM 码属于哪个平台时，只发给那一个平台，避免设备收到重复消息；
  ///  - 未知时发给所有平台（心跳类指令本身无害，设备只会收到实际连通的那一条），
  ///    等标准指令跑一次后就会自动记住平台。
  Future<DispatchOutcome> sendCustomCommand({
    required DeviceInfo device,
    required String dataType,
    Map<String, dynamic> paras = const {},
    String protocol = AppConfig.defaultProtocol,
  }) async {
    final targets = <int>[];
    final remembered = _snPlatform[device.sn];
    if (remembered != null) {
      final idx = _indexOfId(remembered);
      if (idx >= 0 && _sessions[idx].usable) targets.add(idx);
    }
    if (targets.isEmpty) {
      for (var i = 0; i < _sessions.length; i++) {
        if (_sessions[i].usable) targets.add(i);
      }
    }
    if (targets.isEmpty) targets.add(0);

    final tried = <String>[];
    var lastData = <String, dynamic>{};
    var lastIndex = targets.first;
    for (final idx in targets) {
      final s = _sessions[idx];
      tried.add(s.cfg.displayName);
      lastIndex = idx;
      final now = DateTime.now().millisecondsSinceEpoch.toString();
      final String topic;
      final Map<String, dynamic> payload;
      if (protocol == 'self4g') {
        final target = device.deviceNo.isNotEmpty ? device.deviceNo : device.sn;
        topic = '\$sys/devices/10001/$target/commands/request_id=$now';
        payload = {
          'messageID': now,
          'messageId': now,
          'deviceID': target,
          'deviceSN': device.sn,
          'deviceType': '4G',
          'dataType': dataType,
          'code': 1,
          'paras': paras,
        };
      } else {
        topic = 'devices/XiaoLiu/4g/${device.deviceNo}/topic/cmd';
        payload = {
          'cmd': dataType,
          'timestamp': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        };
      }
      try {
        final json = await _requestOn(
          idx,
          'POST',
          '/iot/my-device/send-custom-command',
          body: {
            'deviceId': device.deviceId,
            'topic': topic,
            'payload': jsonEncode(payload),
          },
          // 自定义指令接口会校验设备归属，必须带设备所在租户，否则报"设备不属于当前租户"。
          visitTenantId: device.tenantId,
        );
        lastData = Map<String, dynamic>.from(json['data'] ?? {});
        AppLogger.instance.command(
          '自定义指令 dataType=$dataType | ${device.sn} | 平台=${s.cfg.displayName}',
        );
      } catch (e) {
        AppLogger.instance.error('平台 ${s.cfg.displayName} 自定义指令失败：$e');
      }
    }
    return DispatchOutcome(
      data: lastData,
      platformIndex: lastIndex,
      platformName: _sessions[lastIndex].cfg.displayName,
      platformId: _sessions[lastIndex].cfg.id,
      rejected: false,
      tried: tried,
    );
  }

  // ---------------------------------------------------------------- 回执

  /// 取该设备当前最新一条回执的 id，作为"本次下发之后的新回执"的基线。
  /// 平台的 createTime 只精确到秒，用客户端毫秒时间比较会漏掉刚下发的回执，
  /// 而 id 是自增的，精确可靠。
  Future<int> latestCommandId({
    required String sn,
    int? visitTenantId,
  }) async {
    try {
      final json = await _requestAny(
        'GET',
        '/iot/command/page',
        query: {'pageNo': 1, 'pageSize': 1, 'sn': sn},
        visitTenantId: visitTenantId,
      );
      final list = (json['data']?['list'] as List?) ?? [];
      if (list.isEmpty) return 0;
      return (list.first['id'] as num?)?.toInt() ?? 0;
    } catch (e) {
      AppLogger.instance.error('获取回执基线失败（将退回时间过滤）：$e');
      return 0;
    }
  }

  /// 取该设备最新一条心跳的 id。
  ///
  /// 用途：自定义指令（dataType=131 主动心跳）在新平台上**的指令记录会一直停在
  /// status=0**，设备其实已经应答（心跳表出现了新记录），但平台不会把它标成成功。
  /// 所以用"心跳 id 是否增长"来证明指令确实到达了设备，比等回执可靠。
  Future<int> latestHeartbeatId(String sn) async {
    try {
      final json = await _requestAny(
        'GET',
        '/iot/heartbeat-log/page',
        query: {'pageNo': 1, 'pageSize': 1, 'sn': sn},
      );
      final list = (json['data']?['list'] as List?) ?? [];
      if (list.isEmpty) return 0;
      return (list.first['id'] as num?)?.toInt() ?? 0;
    } catch (e) {
      AppLogger.instance.error('获取心跳基线失败：$e');
      return 0;
    }
  }

  Future<CommandAck?> waitCommandAck({
    required String sn,
    required int sinceMs,
    required String command,
    int? visitTenantId,
    int baselineId = 0,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    // 平台 createTime 只到秒，客户端毫秒时间在同一秒内必然更大，
    // 向下取整到秒并留 3 秒容差，作为没有 id 基线时的兜底过滤。
    final sinceLowerBound = (sinceMs ~/ 1000) * 1000 - 3000;
    final deadline = DateTime.now().add(timeout);
    var scanned = 0;
    var matched = 0;
    while (DateTime.now().isBefore(deadline)) {
      final json = await _requestAny(
        'GET',
        '/iot/command/page',
        // 必须带 sn 让服务端过滤：全平台有 8 万+条指令，只拉前 100 条再本地过滤
        // 会把目标设备的回执挤掉，导致误判"超时未收到回执"。
        query: {'pageNo': 1, 'pageSize': 100, 'sn': sn},
        visitTenantId: visitTenantId,
      );
      final list = (json['data']?['list'] as List?) ?? [];
      scanned = list.length;
      for (final item in list) {
        final row = Map<String, dynamic>.from(item as Map);
        // 保险：服务端已按 sn 过滤，这里再做一次本地校验。
        if (row['sn']?.toString() != sn) continue;
        final id = (row['id'] as num?)?.toInt() ?? 0;
        if (baselineId > 0) {
          // 只认本次下发之后新增的回执。
          if (id <= baselineId) continue;
        } else {
          final createTime = (row['createTime'] as num?)?.toInt() ?? 0;
          if (createTime < sinceLowerBound) continue;
        }
        if (row['command']?.toString() != command) continue;
        matched++;
        final ack = CommandAck.fromJson(row);
        // status=0 是刚下发还没应答的中间态，继续等它变成终态。
        if (ack.settled) return ack;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    // 超时后做最后一次扫描：把平台给出的准确原因
    // （设备未连接当前环境 MQTT / 设备不在线等）挖出来返回，
    // 避免用户只看到一句无用的"等待回执超时"。
    final last = await _latestAckForDevice(
      sn: sn,
      command: command,
      visitTenantId: visitTenantId,
      baselineId: baselineId,
      sinceLowerBound: sinceLowerBound,
    );
    if (last != null) {
      AppLogger.instance.info(
        '回执延迟到达：$command | id=${last.id} status=${last.status} '
        '原因=${last.failReason ?? '-'} | 扫描 $scanned 条 | 命令匹配 $matched 条',
      );
      return last;
    }
    AppLogger.instance.error(
      '回执超时：$command | 扫描 $scanned 条 | 命令匹配 $matched 条 | 基线id=$baselineId',
    );
    return null;
  }

  /// 取该设备在本次下发之后、且命令匹配的最新一条【已终结】回执。
  /// 只返回已终结（success/failed）的记录，避免把 status=0 的中间态
  /// 当成结论抛给用户，那样只会显示一条错误的失败原因。
  Future<CommandAck?> _latestAckForDevice({
    required String sn,
    required String command,
    int? visitTenantId,
    int baselineId = 0,
    required int sinceLowerBound,
  }) async {
    try {
      final json = await _requestAny(
        'GET',
        '/iot/command/page',
        query: {'pageNo': 1, 'pageSize': 100, 'sn': sn},
        visitTenantId: visitTenantId,
      );
      final list = (json['data']?['list'] as List?) ?? [];
      CommandAck? newest;
      for (final item in list) {
        final row = Map<String, dynamic>.from(item as Map);
        if (row['sn']?.toString() != sn) continue;
        final id = (row['id'] as num?)?.toInt() ?? 0;
        if (baselineId > 0) {
          if (id <= baselineId) continue;
        } else {
          final createTime = (row['createTime'] as num?)?.toInt() ?? 0;
          if (createTime < sinceLowerBound) continue;
        }
        if (row['command']?.toString() != command) continue;
        final ack = CommandAck.fromJson(row);
        if (!ack.settled) continue;
        if (newest == null || ack.id > newest.id) newest = ack;
      }
      return newest;
    } catch (e) {
      AppLogger.instance.error('兜底读取最新回执失败：$e');
      return null;
    }
  }

  Future<File> downloadAudio({
    required int audioId,
    required int tenantId,
    required File output,
  }) async {
    final s = _sessions[_primaryIndex];
    await _ensureLoginOn(_primaryIndex);
    final uri = Uri.parse('${s.root}/iot/audio/download').replace(
      queryParameters: {'refType': 'SLICE', 'id': '$audioId'},
    );
    final request = http.Request('GET', uri);
    // 这个接口的租户头和查询类接口**不一样**，很容易踩：
    //   tenant-id       = 登录账号自己的租户（admin 属于 1），不能填设备租户
    //   visit-tenant-id = 设备所在租户（用来切数据域）
    // 一旦把设备租户填进 tenant-id，服务端判成"越权访问其它租户"，
    // 而且是 HTTP 200 + 一小段 JSON 正文拒绝（66 字节）：
    //   {"code":403,"msg":"您无权访问该租户的数据","data":null}
    request.headers['tenant-id'] = s.cfg.tenantId;
    request.headers['visit-tenant-id'] = '$tenantId';
    request.headers['Authorization'] = 'Bearer ${s.token}';
    final response = await s.httpClient.send(request).timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      throw ApiException('音频下载失败：HTTP ${response.statusCode}');
    }
    final bytes = await response.stream.toBytes();
    final contentType = response.headers['content-type'] ?? '';
    if (!_looksLikeAudio(bytes)) {
      // 不拦下来就会把 JSON 错误体存成 .ogg，等到分析阶段才由
      // MediaExtractor 报 Failed to instantiate extractor，真实原因全丢了。
      throw ApiException(_badAudioMessage(bytes, contentType));
    }
    await output.parent.create(recursive: true);
    await output.writeAsBytes(bytes, flush: true);
    AppLogger.instance.info(
      '音频下载完成：${output.path}（${bytes.length} 字节，$contentType）',
    );
    return output;
  }

  /// 录音文件一定以 OggS / RIFF / fLaC / ID3 / mp3 帧头开头，且远大于 1KB。
  /// 服务端出错时返回的是 HTTP 200 + 一小段 JSON，靠这个判定挡掉。
  static bool _looksLikeAudio(List<int> bytes) {
    if (bytes.length < 512) return false;
    bool at(int offset, List<int> sig) {
      if (bytes.length < offset + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (bytes[offset + i] != sig[i]) return false;
      }
      return true;
    }

    if (at(0, [0x4F, 0x67, 0x67, 0x53])) return true; // OggS
    if (at(0, [0x52, 0x49, 0x46, 0x46])) return true; // RIFF
    if (at(0, [0x66, 0x4C, 0x61, 0x43])) return true; // fLaC
    if (at(0, [0x49, 0x44, 0x33])) return true; // ID3
    if (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) return true; // mp3 帧
    return false;
  }

  static String _badAudioMessage(List<int> bytes, String contentType) {
    try {
      final json = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (json is Map) {
        final msg = json['msg']?.toString() ?? '';
        final code = json['code']?.toString() ?? '';
        return '音频下载被服务器拒绝（code=$code）：$msg';
      }
    } catch (_) {}
    return '音频下载内容异常：${bytes.length} 字节，类型=${contentType.isEmpty ? '未知' : contentType}';
  }

  /// 测试某个平台是否能登录（平台管理页"测试连接"用）。
  Future<String> testPlatform(PlatformConfig cfg) async {
    final temp = _Session(cfg);
    try {
      final response = await temp.httpClient.post(
        Uri.parse('${temp.root}/system/auth/login'),
        headers: {'tenant-id': cfg.tenantId, 'Content-Type': 'application/json'},
        body: jsonEncode({'username': cfg.username, 'password': cfg.password}),
      ).timeout(const Duration(seconds: 15));
      final json = jsonDecode(response.body);
      if (json is Map && json['code'] == 0) {
        return '连接正常';
      }
      return '登录失败：${json is Map ? json['msg'] : '未知返回'}';
    } catch (e) {
      return '连接失败：$e';
    } finally {
      temp.httpClient.close();
    }
  }

  void close() {
    for (final s in _sessions) {
      s.httpClient.close();
    }
  }
}
