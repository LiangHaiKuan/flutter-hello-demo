import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../core/logger.dart';
import 'models.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;

  const ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({
    String? baseUrl,
    String? username,
    String? password,
    String? tenantId,
  })  : baseUrl = baseUrl ?? AppConfig.defaultBaseUrl,
        username = username ?? AppConfig.defaultUsername,
        password = password ?? AppConfig.defaultPassword,
        tenantId = tenantId ?? AppConfig.defaultTenantId;

  final String baseUrl;
  final String username;
  final String password;
  final String tenantId;

  String? _accessToken;
  DateTime? _tokenExpiry;
  Future<void>? _loginFuture;
  final http.Client _http = http.Client();

  String get _root => baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;

  Future<void> login() async {
    try {
      final response = await _http.post(
        Uri.parse('$_root/system/auth/login'),
        headers: {'tenant-id': tenantId, 'Content-Type': 'application/json'},
        body: jsonEncode({'username': username, 'password': password}),
      ).timeout(const Duration(seconds: 20));
      final json = _decode(response);
      if (json['code'] != 0 || json['data'] is! Map) {
        final msg = json['msg']?.toString() ?? '未知错误';
        throw ApiException('平台登录失败：$msg');
      }
      final data = json['data'] as Map;
      _accessToken = data['accessToken']?.toString();
      final expires = (data['expiresTime'] as num?)?.toInt() ?? 0;
      // 平台 token 有效期约 30 分钟；提前 1 分钟刷新，避免边界过期。
      _tokenExpiry = expires > 0
          ? DateTime.fromMillisecondsSinceEpoch(expires)
          : DateTime.now().add(const Duration(minutes: 30));
      AppLogger.instance.info('平台登录成功');
    } on TimeoutException {
      throw const ApiException('平台登录超时，请检查手机网络');
    } on SocketException {
      throw const ApiException('平台登录失败：网络连接失败，请检查手机网络');
    }
  }

  Future<void> _ensureLogin() async {
    if (_accessToken == null ||
        _tokenExpiry == null ||
        DateTime.now().isAfter(_tokenExpiry!.subtract(const Duration(minutes: 1)))) {
      // 并发请求共用同一个登录 Future，避免同时打多次登录互相覆盖 token。
      final future = _loginFuture ??= login();
      try {
        await future;
      } finally {
        _loginFuture = null;
      }
    }
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
    int? visitTenantId,
    bool retryAuth = true,
  }) async {
    await _ensureLogin();
    // Dart 的 Uri.queryParameters 只接受 String/Iterable<String>，
    // 传 int（如 pageNo: 1）会抛 type 'int' is not a subtype of type 'Iterable<dynamic>'。
    // 这里统一把值转成字符串，调用方可以放心传数字。
    final safeQuery = query?.map((key, value) => MapEntry(key, value?.toString()));
    final uri = Uri.parse('$_root$path').replace(queryParameters: safeQuery);
    final headers = <String, String>{
      'tenant-id': tenantId,
      'Authorization': 'Bearer $_accessToken',
      'Content-Type': 'application/json',
    };
    if (visitTenantId != null) headers['visit-tenant-id'] = '$visitTenantId';

    final request = http.Request(method, uri);
    request.headers.addAll(headers);
    if (body != null) request.body = jsonEncode(body);

    try {
      final streamed = await _http.send(request).timeout(const Duration(seconds: 20));
      final response = await http.Response.fromStream(streamed);
      final json = _decode(response);
      if ((response.statusCode == 401 || json['code'] == 401) && retryAuth) {
        _accessToken = null;
        await login();
        return await _request(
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
      throw const ApiException('网络超时，请检查手机网络');
    } on SocketException {
      throw const ApiException('网络连接失败，请检查手机网络');
    }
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

  Future<DeviceInfo> queryDevice(String sn) async {
    final json = await _request(
      'GET',
      '/iot/heartbeat-log/page',
      query: {'pageNo': 1, 'pageSize': 20, 'sn': sn},
    );
    final list = (json['data']?['list'] as List?) ?? [];
    if (list.isEmpty) throw ApiException('没有查到 SM 码 $sn 的心跳报文');
    final latest = Map<String, dynamic>.from(list.first as Map);
    Map<String, dynamic>? full;
    for (final item in list) {
      final row = Map<String, dynamic>.from(item as Map);
      final raw = _parseRaw(row['rawPayload']);
      if (raw['dataType']?.toString() == '002') {
        full = raw;
        break;
      }
    }
    final raw = full ?? _parseRaw(latest['rawPayload']);
    return DeviceInfo(
      sn: latest['sn']?.toString() ?? sn,
      deviceId: (latest['deviceId'] as num).toInt(),
      deviceNo: latest['deviceNo']?.toString() ?? '',
      tenantId: (latest['tenantId'] as num?)?.toInt() ?? 1,
      heartbeat: latest,
      rawPayload: raw,
    );
  }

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
    final json = await _request(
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

  Future<Map<String, dynamic>> sendStandardCommand({
    required int deviceId,
    required String command,
    String params = '',
    int? visitTenantId,
  }) async {
    AppLogger.instance.command('$command | deviceId=$deviceId | params=$params');
    final json = await _request(
      'POST',
      '/iot/my-device/send-command',
      body: {
        'deviceIds': [deviceId],
        'command': command,
        'params': params,
      },
      visitTenantId: visitTenantId,
    );
    return Map<String, dynamic>.from(json['data'] ?? {});
  }

  /// 平台下发阶段就拒收（failed>0 且 success==0）时返回 true。
  /// 这说明指令根本没送出去——通常是设备 MQTT 没连当前环境或设备离线。
  /// 此时不要立刻报错，因为平台会在回执表里写入非常精确的原因
  /// （如"设备未连接当前环境的 MQTT 服务"），先把它取出来更有价值。
  static bool isDispatchRejected(Map<String, dynamic> data) {
    final failed = (data['failed'] as num?)?.toInt() ?? 0;
    final success = (data['success'] as num?)?.toInt() ?? 0;
    return failed > 0 && success == 0;
  }

  Future<Map<String, dynamic>> sendCustomCommand({
    required DeviceInfo device,
    required String dataType,
    Map<String, dynamic> paras = const {},
    String protocol = AppConfig.defaultProtocol,
  }) async {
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
    AppLogger.instance.command(
      '自定义指令 dataType=$dataType | protocol=$protocol | ${device.sn}',
    );
    final json = await _request(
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
    return Map<String, dynamic>.from(json['data'] ?? {});
  }

  /// 取该设备当前最新一条回执的 id，作为"本次下发之后的新回执"的基线。
  /// 平台的 createTime 只精确到秒，用客户端毫秒时间比较会漏掉刚下发的回执，
  /// 而 id 是自增的，精确可靠。
  Future<int> latestCommandId({
    required String sn,
    int? visitTenantId,
  }) async {
    try {
      final json = await _request(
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
      final json = await _request(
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
    // 超时后做最后一次全量扫描：不带 sn 过滤也没关系，只取该设备本轮新回执里
    // 最新的一条，把平台给出的准确原因（设备未连接当前环境 MQTT / 设备不在线等）
    // 挖出来返回，避免用户只看到一句无用的"等待回执超时"。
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
  /// 用于超时兜底：平台的失败结论（如"MQTT 未连接当前环境"）往往比 App 的超时
  /// 晚几秒才写入，这条记录里就藏着真正的原因。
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
      final json = await _request(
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
    await _ensureLogin();
    final uri = Uri.parse('$_root/iot/audio/download').replace(
      queryParameters: {'refType': 'SLICE', 'id': '$audioId'},
    );
    final request = http.Request('GET', uri);
    request.headers['tenant-id'] = '$tenantId';
    request.headers['visit-tenant-id'] = '$tenantId';
    request.headers['Authorization'] = 'Bearer $_accessToken';
    final response = await _http.send(request).timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      throw ApiException('音频下载失败：HTTP ${response.statusCode}');
    }
    final bytes = await response.stream.toBytes();
    await output.parent.create(recursive: true);
    await output.writeAsBytes(bytes, flush: true);
    AppLogger.instance.info('音频下载完成：${output.path}（${bytes.length} 字节）');
    return output;
  }

  void close() => _http.close();
}
