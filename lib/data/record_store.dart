import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../ble/ota_runner.dart';
import '../util/a4_log.dart';
import 'ota_record.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 产线数据记录仓库（内存 + 磁盘持久化）
///
/// - 一轮升级（点一次「开始批量升级」）= 一张表 = 一个 [OtaRound]；
/// - 每台设备结束（成功/失败）都追加一行，并立即落盘，
///   App 被杀/手机重启后再次打开会自动恢复；
/// - 数据只存本机（应用私有目录），不联网。
///
/// **按系列隔离**：每个系列一份独立存储，互不可见——
///   - A4  → `<应用文档目录>/A4OTA/records.json`（兼容历史数据，目录名不变）
///   - 其它 → `<应用文档目录>/<系列id>OTA/records.json`（如 `R4_7OTA/`）
///   选择哪个系列，打开的就是哪个系列的记录；换系列自动换文件。
/// 导出的 CSV 同理：`<系列id>记录_第N轮_….csv`。
/// ═══════════════════════════════════════════════════════════════════
class RecordStore extends ChangeNotifier {
  /// [seriesId] 决定记录存哪个目录（见类注释）。A4 沿用旧目录以兼容历史数据。
  /// [schema] 决定表结构与 CSV 版本号（通用系列用 [OtaRecordSchema.generic]）。
  RecordStore({this.seriesId = 'A4', OtaRecordSchema? schema})
      : schema = schema ?? _schemaFor(seriesId);

  /// 所属产品系列标识（如 'A4'、'R4_7'、'GENERIC'）。
  final String seriesId;

  /// 本系列用的表结构（界面表格 + CSV 导出口径一致）。
  final OtaRecordSchema schema;

  static OtaRecordSchema _schemaFor(String seriesId) =>
      seriesId == 'GENERIC' ? OtaRecordSchema.generic : OtaRecordSchema.current;

  String get _dirName => seriesId == 'A4' ? 'A4OTA' : '${seriesId}OTA';

  final List<OtaRound> _rounds = <OtaRound>[];
  List<OtaRound> get rounds => List.unmodifiable(_rounds);

  bool get isEmpty => _rounds.isEmpty;

  /// 当前查看第几张表（0 起）。
  int _currentIndex = 0;
  int get currentIndex =>
      _currentIndex.clamp(0, _rounds.isEmpty ? 0 : _rounds.length - 1);

  OtaRound? get currentRound =>
      _rounds.isEmpty ? null : _rounds[currentIndex.clamp(0, _rounds.length - 1)];

  bool _loaded = false;
  bool get loaded => _loaded;

  /// 本轮开始时的固件名（用于表标题）。
  String _pendingFirmwareName = '';

  /// 是否已为「本轮」建了表（点开始后，第一台结束才真正建表）。
  bool _pendingRoundCreated = true;

  /// 导出目录（界面展示/分享用）。
  String _exportDirPath = '';
  String get exportDirPath => _exportDirPath;

  // -------------------- 加载 / 保存 --------------------

  Future<Directory> _baseDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}$_dirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  File? _cacheFile;

  Future<File> _recordFile() async {
    if (_cacheFile != null) return _cacheFile!;
    final dir = await _baseDir();
    _cacheFile = File('${dir.path}${Platform.pathSeparator}records.json');
    _exportDirPath = '${dir.path}${Platform.pathSeparator}export';
    return _cacheFile!;
  }

  /// App 启动时调用：恢复上次全部记录。
  Future<void> load() async {
    if (_loaded) return;
    try {
      final f = await _recordFile();
      if (await f.exists()) {
        final text = await f.readAsString();
        final data = jsonDecode(text);
        if (data is Map) {
          final list = (data['rounds'] as List?) ?? const [];
          _rounds
            ..clear()
            ..addAll(list.map(
                (e) => OtaRound.fromJson((e as Map).cast<String, dynamic>())));
          // 默认展示最新一张表
          _currentIndex = _rounds.isEmpty ? 0 : _rounds.length - 1;
          A4LoadLog.info('已加载历史记录：${_rounds.length} 张表，'
              '共 ${_rounds.fold<int>(0, (s, r) => s + r.records.length)} 条');
        }
      } else {
        A4LoadLog.info('首次运行，暂无历史记录');
      }
    } catch (e) {
      A4LoadLog.info('加载历史记录失败（忽略，从空开始）: $e');
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final f = await _recordFile();
      final data = {
        'app': 'A4_Batch_OTA',
        'schema': schema.id,
        'savedAt': _nowText(),
        'rounds': _rounds.map((r) => r.toJson()).toList(),
      };
      await f.writeAsString(
          const JsonEncoder.withIndent('  ').convert(data), flush: true);
    } catch (e) {
      A4LoadLog.info('保存记录失败: $e');
    }
  }

  // -------------------- 轮次管理 --------------------

  /// 开始新一轮（点「开始批量升级」时调用）。
  /// 本轮第一台设备结束后才会真正建表（没记录就不显示表格）。
  void beginRound(String firmwareName) {
    _pendingFirmwareName = firmwareName;
    _pendingRoundCreated = false;
  }

  OtaRound _ensureRound() {
    if (!_pendingRoundCreated || _rounds.isEmpty) {
      final now = DateTime.now();
      final round = OtaRound(
        id: now.millisecondsSinceEpoch.toString(),
        createdAt: _readableTime(now),
        firmwareName: _pendingFirmwareName,
      );
      _rounds.add(round);
      _pendingRoundCreated = true;
      _currentIndex = _rounds.length - 1;
      A4LoadLog.info('新建第 ${_rounds.length} 张数据表（固件: $_pendingFirmwareName）');
      return round;
    }
    // 已有本轮表：继续往最后一张追加
    return _rounds.last;
  }

  /// 单台设备结束：写入一行记录（成功/失败都记）。
  Future<void> addFromResult(String sm, OtaResult result) async {
    final round = _ensureRound();
    final info = result.infoAfter ?? result.infoBefore;
    round.records.add(OtaRecord(
      sm: sm,
      success: result.success,
      reason: result.errorMessage ?? '',
      versionBefore: result.versionBefore ?? '',
      versionAfter: result.versionAfter ?? '',
      timeText: _nowText(),
      durationMs: result.durationMs,
      rawReplyHex: info?.rawReplyHex ?? '',
      infoBefore: result.infoBefore,
      infoAfter: result.infoAfter,
    ));
    _currentIndex = _rounds.length - 1;
    await _save();
    notifyListeners();
  }

  void selectRound(int index) {
    if (_rounds.isEmpty) return;
    final i = index.clamp(0, _rounds.length - 1);
    if (i == _currentIndex) return;
    _currentIndex = i;
    notifyListeners();
  }

  void prevRound() => selectRound(currentIndex - 1);

  void nextRound() => selectRound(currentIndex + 1);

  /// 删除当前这张表。
  Future<void> deleteCurrentRound() async {
    if (_rounds.isEmpty) return;
    final i = currentIndex;
    _rounds.removeAt(i);
    if (_currentIndex >= _rounds.length) {
      _currentIndex = _rounds.isEmpty ? 0 : _rounds.length - 1;
    }
    await _save();
    notifyListeners();
  }

  /// 删除全部表。
  Future<void> deleteAll() async {
    _rounds.clear();
    _currentIndex = 0;
    _pendingRoundCreated = true;
    await _save();
    notifyListeners();
  }

  // -------------------- CSV 导出 --------------------

  /// 导出指定表为 CSV 文件，返回文件路径。
  ///
  /// CSV 第 1 行写「表结构版本号 + 固件文件名」，
  /// 固件名取自本轮开始时记录的 .bin 文件名。
  Future<String?> exportRound(int index, {OtaRecordSchema? schema}) async {
    if (_rounds.isEmpty) return null;
    final i = index.clamp(0, _rounds.length - 1);
    final round = _rounds[i];
    final sch = schema ?? this.schema;
    final csv = sch.buildCsv(round.records, firmwareName: round.firmwareName);
    final name = '${seriesId}记录_第${i + 1}轮_${_fileStamp()}.csv';
    return _writeCsv(name, csv);
  }

  /// 导出全部表（每张表一个 CSV 文件），返回文件路径列表。
  Future<List<String>> exportAll({OtaRecordSchema? schema}) async {
    final paths = <String>[];
    for (var i = 0; i < _rounds.length; i++) {
      final p = await exportRound(i, schema: schema);
      if (p != null) paths.add(p);
    }
    return paths;
  }

  Future<String?> _writeCsv(String name, String csv) async {
    try {
      final base = await _baseDir();
      final dir =
          Directory('${base.path}${Platform.pathSeparator}export');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      _exportDirPath = dir.path;
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      await f.writeAsString(csv, flush: true);
      A4LoadLog.info('CSV 已导出: ${f.path}');
      return f.path;
    } catch (e) {
      A4LoadLog.info('CSV 导出失败: $e');
      return null;
    }
  }

  // -------------------- 小工具 --------------------

  static String _p2(int v) => v.toString().padLeft(2, '0');

  static String _nowText() {
    final t = DateTime.now();
    return '${t.year}-${_p2(t.month)}-${_p2(t.day)} '
        '${_p2(t.hour)}:${_p2(t.minute)}:${_p2(t.second)}';
  }

  static String _readableTime(DateTime t) => '${t.year}-${_p2(t.month)}-'
      '${_p2(t.day)} ${_p2(t.hour)}:${_p2(t.minute)}';

  static String _fileStamp() {
    final t = DateTime.now();
    return '${t.year}${_p2(t.month)}${_p2(t.day)}_'
        '${_p2(t.hour)}${_p2(t.minute)}${_p2(t.second)}';
  }
}

/// 记录存取日志（低频，走阶段日志，产线可见）。
class A4LoadLog {
  static void info(String msg) => A4Log.stage(msg);
}
