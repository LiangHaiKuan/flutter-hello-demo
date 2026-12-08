import 'dart:convert';
import 'dart:typed_data';

import '../util/a4_log.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 设备信息协议（0x93 查询回包）解析
///
/// 下发（10 字节，App → 设备）：
///   FF 55 AA 05 93 [时间戳 4B 大端 Unix 秒] [深度休眠 00/01]
///   注意：深度休眠位必须填 00，填 01 设备回复后会自动关机。
///
/// 回包（87 字节，设备 → App）：
///   FF 55 AA 4D 93 [LTV 数据区] FF 55 AA 00 2F
///   LTV 格式：Type(1B) + Length(1B) + Value(Length 字节)，逐项解析。
///
/// 【扩展方式】设备后续新增字段时，只需在 [DeviceInfoParser.fields] 里
/// 增加一条 [DeviceInfoFieldDef]（type / key / 中文列名 / 解析函数），
/// 解析、CSV 列、界面表格三处会自动跟着变，无需改解析循环。
/// 未登记的 Type 不会报错：原始字节会保留在 [DeviceInfo.unknownFields]，
/// 并在日志里提示，方便发现协议升级。
/// ═══════════════════════════════════════════════════════════════════

/// 单个 LTV 字段的定义。
class DeviceInfoFieldDef {
  const DeviceInfoFieldDef({
    required this.type,
    required this.key,
    required this.label,
    required this.expectedLength,
    required this.decode,
  });

  /// LTV 里的 Type 字节。
  final int type;

  /// 稳定键名（记录/CSV/JSON 使用，**不要随意修改**，否则历史数据分析会错位）。
  final String key;

  /// 中文列名（表格标题、CSV 第 2 行）。
  final String label;

  /// 协议规定的长度（仅用于校验与日志，解析以实际 Length 为准）。
  final int expectedLength;

  /// 把 Value 字节解析成可读值。
  final Object? Function(Uint8List value) decode;
}

/// 一次查询解析出的完整设备信息。
class DeviceInfo {
  DeviceInfo({
    required this.values,
    required this.rawPayload,
    required this.rawReply,
    required this.unknownFields,
  });

  /// key → 解析后的值（int / String）。
  final Map<String, Object?> values;

  /// LTV 数据区原始字节。
  final Uint8List rawPayload;

  /// 完整回包原始字节。
  final Uint8List rawReply;

  /// 未登记的 Type 描述（"type=0x0F len=3 hex=..."）。
  final List<String> unknownFields;

  String str(String key) => (values[key] ?? '').toString();

  int? intOf(String key) {
    final v = values[key];
    return v is int ? v : null;
  }

  String get mac => str(DeviceInfoParser.kMac);
  String get sn => str(DeviceInfoParser.kSn);
  String get firmwareVersion => str(DeviceInfoParser.kFirmwareVersion);
  int? get battery => intOf(DeviceInfoParser.kBattery);
  int? get chargeState => intOf(DeviceInfoParser.kChargeState);
  int? get deviceTimestamp => intOf(DeviceInfoParser.kDeviceTimestamp);
  int? get rssi => intOf(DeviceInfoParser.kRssi);
  int? get tfTotalMb => intOf(DeviceInfoParser.kTfTotal);
  int? get tfFreeMb => intOf(DeviceInfoParser.kTfFree);
  int? get deepSleep => intOf(DeviceInfoParser.kDeepSleep);

  /// 充电状态的中文描述（0=未充电；3=充电中(USB)；1/2=中间态）。
  String get chargeStateText {
    return switch (chargeState) {
      0 => '未充电',
      1 => '充电中(中间态1)',
      2 => '充电中(中间态2)',
      3 => '充电中(USB)',
      null => '',
      _ => '未知($chargeState)',
    };
  }

  /// 按字段 key 取展示字符串（特殊字段做友好格式化，如充电状态转中文）。
  ///
  /// 表格 / CSV 列统一走这里，新增字段无需改展示层。
  String displayOf(String key) {
    if (key == DeviceInfoParser.kChargeState) return chargeStateText;
    final v = values[key];
    return v?.toString() ?? '';
  }

  /// 回包 16 进制字符串（CSV 原始数据列用）。
  String get rawReplyHex => DeviceInfoParser.toHex(rawReply);

  /// 按字段顺序输出「中文名=值」清单，用于日志。
  String describe() {
    final sb = StringBuffer();
    for (final f in DeviceInfoParser.fields) {
      final v = values[f.key];
      if (v == null) continue;
      if (sb.isNotEmpty) sb.write(', ');
      sb.write('${f.label}=$v');
    }
    return sb.toString();
  }
}

/// 解析结果 + 失败原因（便于产线日志定位）。
class DeviceInfoParseResult {
  const DeviceInfoParseResult({this.info, this.error});

  final DeviceInfo? info;
  final String? error;

  bool get ok => info != null;
}

class DeviceInfoParser {
  DeviceInfoParser._();

  // ---- 帧结构常量 ----
  static const int frameHead0 = 0xFF;
  static const int frameHead1 = 0x55;
  static const int frameHead2 = 0xAA;

  /// 查询指令字（App → 设备）。
  static const int cmdQueryInfo = 0x93;

  /// 回包尾部（4 字节）。
  static const List<int> frameTail = [0xFF, 0x55, 0xAA, 0x00, 0x2F];

  // ---- 字段键名（稳定，勿改）----
  static const String kMac = 'mac';
  static const String kSn = 'sn';
  static const String kBattery = 'battery';
  static const String kChargeState = 'charge_state';
  static const String kDeviceTimestamp = 'device_timestamp';
  static const String kRssi = 'rssi';
  static const String kTfTotal = 'tf_total';
  static const String kTfFree = 'tf_free';
  static const String kDeepSleep = 'deep_sleep';
  static const String kFirmwareVersion = 'firmware_version';

  /// 字段注册表（**新增协议字段只改这里**）。
  ///
  /// 顺序即表格/CSV 的展示顺序。
  static final List<DeviceInfoFieldDef> fields = <DeviceInfoFieldDef>[
    DeviceInfoFieldDef(
      type: 0x01,
      key: kMac,
      label: 'MAC',
      expectedLength: 6,
      decode: (v) => v.map(_hex2).join(':').toUpperCase(),
    ),
    DeviceInfoFieldDef(
      type: 0x02,
      key: kSn,
      label: '设备SN',
      expectedLength: 16,
      decode: (v) => _asciiTrim(v),
    ),
    DeviceInfoFieldDef(
      type: 0x03,
      key: kBattery,
      label: '电量%',
      expectedLength: 1,
      decode: (v) => v.isEmpty ? null : v[0],
    ),
    DeviceInfoFieldDef(
      type: 0x04,
      key: kChargeState,
      label: '充电状态',
      expectedLength: 1,
      decode: (v) => v.isEmpty ? null : v[0],
    ),
    DeviceInfoFieldDef(
      type: 0x05,
      key: kDeviceTimestamp,
      label: '设备时间戳',
      expectedLength: 4,
      decode: (v) => _uint32BE(v),
    ),
    DeviceInfoFieldDef(
      type: 0x06,
      key: kRssi,
      label: 'RSSI(dBm)',
      expectedLength: 1,
      decode: (v) => v.isEmpty ? null : (v[0] > 127 ? v[0] - 256 : v[0]),
    ),
    DeviceInfoFieldDef(
      type: 0x07,
      key: kTfTotal,
      label: 'TF总容量(MB)',
      expectedLength: 4,
      decode: (v) => _uint32BE(v),
    ),
    DeviceInfoFieldDef(
      type: 0x08,
      key: kTfFree,
      label: 'TF剩余(MB)',
      expectedLength: 4,
      decode: (v) => _uint32BE(v),
    ),
    DeviceInfoFieldDef(
      type: 0x09,
      key: kDeepSleep,
      label: '深度休眠',
      expectedLength: 1,
      decode: (v) => v.isEmpty ? null : v[0],
    ),
    // 0x0A~0x0D 为保留位（恒 00），不解析、不入表。
    DeviceInfoFieldDef(
      type: 0x0E,
      key: kFirmwareVersion,
      label: '固件版本',
      expectedLength: 5,
      decode: (v) => _asciiTrim(v),
    ),
  ];

  static final Map<int, DeviceInfoFieldDef> _byType = {
    for (final f in fields) f.type: f
  };

  /// 按 key 查字段定义（CSV/表格构造列时用）。
  static DeviceInfoFieldDef? fieldByKey(String key) {
    for (final f in fields) {
      if (f.key == key) return f;
    }
    return null;
  }

  /// 计算回包总长度：5（头+长度+命令）+ payload + 5（尾部）。
  /// 长度字节为 payload 长度。
  static int frameLengthFromHeader(Uint8List buf, int offset) {
    if (buf.length < offset + 5) return -1;
    final payloadLen = buf[offset + 3];
    return 5 + payloadLen + frameTail.length;
  }

  /// 判断 [buf] 的 [offset] 处是否是一条完整的 0x93 回包。
  static bool isCompleteInfoFrame(Uint8List buf, int offset) {
    if (buf.length < offset + 10) return false;
    if (buf[offset] != frameHead0 ||
        buf[offset + 1] != frameHead1 ||
        buf[offset + 2] != frameHead2) {
      return false;
    }
    if (buf[offset + 4] != cmdQueryInfo) return false;
    final total = frameLengthFromHeader(buf, offset);
    if (total <= 0) return false;
    if (buf.length < offset + total) return false;
    // 尾部校验（有的固件可能不带尾，允许宽松：仅当尾部够长时比对）
    final tailStart = offset + total - frameTail.length;
    for (var i = 0; i < frameTail.length; i++) {
      if (buf[tailStart + i] != frameTail[i]) return false;
    }
    return true;
  }

  /// 从缓冲区中找出第一条完整的 0x93 回包，返回其起始下标；没有返回 -1。
  static int findInfoFrameStart(Uint8List buf) {
    for (var i = 0; i + 10 <= buf.length; i++) {
      if (buf[i] == frameHead0 &&
          buf[i + 1] == frameHead1 &&
          buf[i + 2] == frameHead2 &&
          buf[i + 4] == cmdQueryInfo) {
        if (isCompleteInfoFrame(buf, i)) return i;
      }
    }
    return -1;
  }

  /// 解析完整回包。
  static DeviceInfoParseResult parse(List<int> reply) {
    final buf = Uint8List.fromList(reply);
    if (buf.length < 15) {
      return DeviceInfoParseResult(
          error: '回包过短（${buf.length} 字节），无法解析');
    }
    if (buf[0] != frameHead0 || buf[1] != frameHead1 || buf[2] != frameHead2) {
      return DeviceInfoParseResult(
          error: '帧头错误（应为 FF 55 AA，实际 ${toHex(buf.take(3).toList())}）');
    }
    if (buf.length > 4 && buf[4] != cmdQueryInfo) {
      return DeviceInfoParseResult(
          error: '命令字不是 0x93（实际 0x${_hex2(buf[4])}）');
    }

    // 数据区范围：优先按尾部标记裁，其次按长度字节裁
    final declaredLen = buf[3];
    var start = 5;
    var end = buf.length;
    final tailLen = frameTail.length;
    if (buf.length >= start + tailLen &&
        _matchesAt(buf, buf.length - tailLen, frameTail)) {
      end = buf.length - tailLen;
    } else if (start + declaredLen <= buf.length) {
      end = start + declaredLen;
    }

    final values = <String, Object?>{};
    final unknown = <String>[];
    var i = start;
    while (i + 2 <= end) {
      final type = buf[i];
      final len = buf[i + 1];
      final valueStart = i + 2;
      final valueEnd = valueStart + len;
      if (valueEnd > end) {
        A4Log.stage('⚠️ 设备信息解析：字段 0x${_hex2(type)} 声明长度 $len 越界，'
            '剩余 ${end - valueStart} 字节，停止解析');
        break;
      }
      final value = Uint8List.sublistView(buf, valueStart, valueEnd);
      final def = _byType[type];
      if (def == null) {
        // 未登记字段：保留原始字节，便于发现协议升级
        if (type >= 0x0A && type <= 0x0D) {
          // 保留位：静默跳过
        } else {
          unknown.add('type=0x${_hex2(type)} len=$len '
              'hex=${toHex(value)}');
        }
      } else {
        try {
          values[def.key] = def.decode(value);
        } catch (e) {
          A4Log.stage('⚠️ 设备信息解析：字段 ${def.label}(0x${_hex2(type)}) '
              '解析失败: $e');
        }
        if (len != def.expectedLength) {
          A4Log.stage('⚠️ 设备信息字段 ${def.label} 长度异常：'
              '协议 ${def.expectedLength}B，实际 ${len}B（已按实际长度解析）');
        }
      }
      i = valueEnd;
    }

    if (values.isEmpty) {
      return DeviceInfoParseResult(
          error: 'LTV 数据区未解析出任何已登记字段（共 ${end - start} 字节）');
    }

    if (unknown.isNotEmpty) {
      A4Log.stage('ℹ️ 检测到未登记的协议字段（可能是新固件新增）：'
          '${unknown.join(' | ')}');
    }

    return DeviceInfoParseResult(
      info: DeviceInfo(
        values: values,
        rawPayload: Uint8List.fromList(
            Uint8List.sublistView(buf, start, end)),
        rawReply: buf,
        unknownFields: unknown,
      ),
    );
  }

  // -------------------- 小工具 --------------------

  static bool _matchesAt(Uint8List buf, int offset, List<int> pattern) {
    if (offset < 0 || offset + pattern.length > buf.length) return false;
    for (var i = 0; i < pattern.length; i++) {
      if (buf[offset + i] != pattern[i]) return false;
    }
    return true;
  }

  static String _hex2(int b) =>
      b.toRadixString(16).padLeft(2, '0').toUpperCase();

  /// ASCII 字符串：去掉 0x00 / 0xFF 填充与首尾空白。
  static String _asciiTrim(Uint8List v) {
    final bytes = <int>[];
    for (final b in v) {
      if (b == 0x00 || b == 0xFF) continue;
      bytes.add(b);
    }
    try {
      return utf8.decode(bytes, allowMalformed: true).trim();
    } catch (_) {
      return bytes.map((b) => String.fromCharCode(b)).join().trim();
    }
  }

  static int? _uint32BE(Uint8List v) {
    if (v.length < 4) return null;
    return (v[0] << 24) | (v[1] << 16) | (v[2] << 8) | v[3];
  }

  static String toHex(List<int> bytes) => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');
}
