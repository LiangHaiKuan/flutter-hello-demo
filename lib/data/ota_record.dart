import 'dart:typed_data';

import '../ble/device_info.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 产线数据记录模型 + CSV 表结构（版本化）
///
/// CSV 文件结构（每轮一张表）：
///   第 1 行：**元信息行**（只有 3 个格子）
///      第 1 列 = 表结构版本号（如 `A4REC-V2`，解析脚本先读它决定列规则）
///      第 2 列 = 空
///      第 3 列 = **本次升级用的固件文件名**（.bin 的文件名）
///   第 2 行：列标题（中文）
///   第 3 行起：一台设备一行。
///
/// **注意别混**：第 1 行第 3 列是「固件文件名」，
/// 而「升级前版本 / 升级后版本」两列是**设备 0x93 回包里读到的版本号**，
/// 两者完全不是一回事（一个是电脑上的文件，一个是设备里的固件版本）。
///
/// **列顺序一旦发布就不要改**；需要调整时新增一个 [OtaRecordSchema] 版本。
/// ═══════════════════════════════════════════════════════════════════

/// 一列的定义（标题 + 表格宽度 + 取值函数）。
class OtaColumnDef {
  const OtaColumnDef({
    required this.key,
    required this.label,
    required this.width,
    required this.value,
  });

  /// 稳定键名（JSON 持久化用）。
  final String key;

  /// 中文列名（CSV 第 2 行 / 表头）。
  final String label;

  /// 表格里的列宽（逻辑像素）。
  final double width;

  /// 从记录中取该列的展示值。
  final String Function(OtaRecord) value;
}

/// 单台设备的一条记录。
class OtaRecord {
  OtaRecord({
    required this.sm,
    required this.success,
    required this.reason,
    required this.versionBefore,
    required this.versionAfter,
    required this.timeText,
    required this.durationMs,
    this.rawReplyHex = '',
    this.infoBefore,
    this.infoAfter,
  });

  /// SM 码（产线录入的设备 SN，CSV 第 1 列）。
  final String sm;
  final bool success;

  /// 失败原因（成功时为空）。
  final String reason;

  /// 升级前版本号（0x93 回包的 0x0E 字段）。
  final String versionBefore;

  /// 升级后版本号。
  final String versionAfter;

  /// 完成时间（本地时间字符串）。
  final String timeText;
  final int durationMs;

  /// 设备回包原始 16 进制（CSV 原始数据列用；持久化后仍保留）。
  final String rawReplyHex;

  /// 升级前采集到的完整设备信息（可能为 null：查询失败）。
  final DeviceInfo? infoBefore;

  /// 升级后采集到的完整设备信息。
  final DeviceInfo? infoAfter;

  String get resultText => success ? '成功' : '失败';

  /// 记录用的设备信息：优先取升级后的（反映当前真实状态）。
  DeviceInfo? get info => infoAfter ?? infoBefore;

  Map<String, dynamic> toJson() => {
        'sm': sm,
        'success': success,
        'reason': reason,
        'versionBefore': versionBefore,
        'versionAfter': versionAfter,
        'timeText': timeText,
        'durationMs': durationMs,
        'rawReplyHex': rawReplyHex,
        // 设备信息按 key → value 存（字段增删不破坏历史数据）
        'infoBefore': infoBefore?.values,
        'infoAfter': infoAfter?.values,
      };

  static OtaRecord fromJson(Map<String, dynamic> j) {
    DeviceInfo? buildInfo(Map<String, dynamic>? values) {
      if (values == null) return null;
      return DeviceInfo(
        values: Map<String, Object?>.from(values),
        rawPayload: Uint8List(0),
        rawReply: Uint8List(0),
        unknownFields: const [],
      );
    }

    return OtaRecord(
      sm: (j['sm'] ?? '').toString(),
      success: j['success'] == true,
      reason: (j['reason'] ?? '').toString(),
      versionBefore: (j['versionBefore'] ?? '').toString(),
      versionAfter: (j['versionAfter'] ?? '').toString(),
      timeText: (j['timeText'] ?? '').toString(),
      durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
      rawReplyHex: (j['rawReplyHex'] ?? '').toString(),
      infoBefore:
          buildInfo((j['infoBefore'] as Map?)?.cast<String, dynamic>()),
      infoAfter: buildInfo((j['infoAfter'] as Map?)?.cast<String, dynamic>()),
    );
  }
}

/// 一轮升级 = 一张表。
class OtaRound {
  OtaRound({
    required this.id,
    required this.createdAt,
    required this.firmwareName,
    List<OtaRecord>? records,
  }) : records = records ?? <OtaRecord>[];

  /// 唯一 id（用开始时间戳生成）。
  final String id;
  final String createdAt;
  final String firmwareName;
  final List<OtaRecord> records;

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt,
        'firmwareName': firmwareName,
        'records': records.map((r) => r.toJson()).toList(),
      };

  static OtaRound fromJson(Map<String, dynamic> j) => OtaRound(
        id: (j['id'] ?? '').toString(),
        createdAt: (j['createdAt'] ?? '').toString(),
        firmwareName: (j['firmwareName'] ?? '').toString(),
        records: ((j['records'] as List?) ?? const [])
            .map((e) => OtaRecord.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

/// CSV 表结构定义（版本化）。
///
/// 【新增一列 / 调整顺序时】：
///   1. 复制一份 v1 改成 v2，改 [_id] 与列定义；
///   2. 把 [current] 指向新版本；
///   3. 历史 JSON 记录仍可导出为老版本表（由导出时传的 schema 决定）。
class OtaRecordSchema {
  const OtaRecordSchema({required this.id, required this.columns});

  /// 版本标识，写入 CSV 第 1 行，例如 `A4REC-V1`。
  final String id;
  final List<OtaColumnDef> columns;

  static OtaRecordSchema get current => v1;

  /// 版本 2（本次：CSV 第 1 行改为「版本号 / 空 / 固件文件名」）。
  ///
  /// 第 1 列 SM 码、第 2 列 OTA 结果、第 3 列失败原因，之后的列顺序
  /// 即协议字段顺序 + 原始回包。
  ///
  /// 【下一版固件在 0x93 回包里新增字段时】
  ///   1. 只在 [DeviceInfoParser.fields] 里加一条字段定义（解析自动生效）；
  ///   2. 把这里的 [id] 改成 `A4REC-V3`（标识列顺序已变化，
  ///      数据分析脚本按第 1 行版本号选解析规则，不会错位）；
  ///   CSV 列与界面表格列会**自动**多出一列，无需手工维护。
  static final OtaRecordSchema v1 = OtaRecordSchema(
    id: 'A4REC-V2',
    columns: [
      OtaColumnDef(
        key: 'sm',
        label: 'SM码',
        width: 160,
        value: (r) => r.sm,
      ),
      OtaColumnDef(
        key: 'result',
        label: 'OTA结果',
        width: 80,
        value: (r) => r.resultText,
      ),
      OtaColumnDef(
        key: 'reason',
        label: '失败原因',
        width: 260,
        value: (r) => r.reason,
      ),
      OtaColumnDef(
        key: 'version_before',
        label: '升级前版本',
        width: 110,
        value: (r) => r.versionBefore,
      ),
      OtaColumnDef(
        key: 'version_after',
        label: '升级后版本',
        width: 110,
        value: (r) => r.versionAfter,
      ),
      OtaColumnDef(
        key: 'time',
        label: '完成时间',
        width: 150,
        value: (r) => r.timeText,
      ),
      OtaColumnDef(
        key: 'duration',
        label: '耗时(s)',
        width: 80,
        value: (r) => (r.durationMs / 1000).toStringAsFixed(1),
      ),
      // ---- 设备信息列：由协议字段注册表自动生成 ----
      ..._deviceInfoColumns(),
      OtaColumnDef(
        key: 'raw',
        label: '原始回包HEX',
        width: 420,
        value: (r) => r.rawReplyHex,
      ),
    ],
  );

  /// 设备信息列宽（未列出的字段用默认宽度）。
  static const Map<String, double> _deviceColumnWidths = {
    DeviceInfoParser.kMac: 150,
    DeviceInfoParser.kSn: 160,
    DeviceInfoParser.kBattery: 70,
    DeviceInfoParser.kChargeState: 100,
    DeviceInfoParser.kDeviceTimestamp: 120,
    DeviceInfoParser.kRssi: 90,
    DeviceInfoParser.kTfTotal: 120,
    DeviceInfoParser.kTfFree: 110,
    DeviceInfoParser.kDeepSleep: 90,
    DeviceInfoParser.kFirmwareVersion: 140,
  };

  static const double _defaultDeviceColumnWidth = 110;

  /// 通用系列的表结构（没有 SM 码，用 MAC 标识设备）。
  ///
  /// 列：MAC 地址 / OTA 结果 / 失败原因 / 耗时 / 完成时间。
  /// CSV 第 1 行的规则与 A4 一致（第 1 列版本号、第 3 列固件文件名）。
  static final OtaRecordSchema generic = OtaRecordSchema(
    id: 'GENREC-V1',
    columns: [
      OtaColumnDef(
        key: 'mac',
        label: 'MAC地址',
        width: 170,
        value: (r) => r.sm,
      ),
      OtaColumnDef(
        key: 'result',
        label: 'OTA结果',
        width: 80,
        value: (r) => r.resultText,
      ),
      OtaColumnDef(
        key: 'reason',
        label: '失败原因',
        width: 260,
        value: (r) => r.reason,
      ),
      OtaColumnDef(
        key: 'duration',
        label: '耗时(s)',
        width: 80,
        value: (r) => (r.durationMs / 1000).toStringAsFixed(1),
      ),
      OtaColumnDef(
        key: 'time',
        label: '完成时间',
        width: 150,
        value: (r) => r.timeText,
      ),
    ],
  );

  /// 按 [DeviceInfoParser.fields] 自动生成列（新增协议字段 → 自动多一列）。
  static List<OtaColumnDef> _deviceInfoColumns() {
    return DeviceInfoParser.fields.map((f) {
      return OtaColumnDef(
        key: f.key,
        label: f.label,
        width: _deviceColumnWidths[f.key] ?? _defaultDeviceColumnWidth,
        value: (r) => r.info?.displayOf(f.key) ?? '',
      );
    }).toList();
  }

  /// 第 1 行（元信息行）：`版本号, , 固件文件名`。
  /// 第 1 列版本号供解析脚本判定列规则；第 3 列是本轮升级用的 .bin 文件名。
  String headerLine(String firmwareName) =>
      '$id,,${_csvCell(firmwareName)}';

  /// 第 2 行：列标题。
  String get titleLine => columns.map((c) => _csvCell(c.label)).join(',');

  /// 单条记录 → CSV 行。
  String rowOf(OtaRecord record) =>
      columns.map((c) => _csvCell(c.value(record))).join(',');

  /// 整表 CSV 文本。带 UTF-8 BOM 方便 Excel 直接打开。
  String buildCsv(List<OtaRecord> records, {String firmwareName = ''}) {
    final sb = StringBuffer('\uFEFF');
    sb.writeln(headerLine(firmwareName));
    sb.writeln(titleLine);
    for (final r in records) {
      sb.writeln(rowOf(r));
    }
    return sb.toString();
  }

  static String _csvCell(String raw) {
    var v = raw.replaceAll('\r', ' ').replaceAll('\n', ' ');
    if (v.contains(',') || v.contains('"')) {
      v = '"${v.replaceAll('"', '""')}"';
    }
    return v;
  }
}
