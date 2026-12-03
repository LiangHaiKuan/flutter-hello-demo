import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../util/a4_log.dart';
import 'send_record.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 下发记录仓库（内存 + 磁盘持久化）
///
/// - 一轮（点一次「开始批量下发」）= 一张表 = 一个 [SendRound]；
/// - 每台结束（成功/失败）追加一行并立即落盘，App 被杀后重开自动恢复；
/// - **按系列隔离**：`<应用文档目录>/<系列id>SEND/records.json`，
///   选哪个系列就看哪个系列的表，互不可见；
/// - 数据只存本机，不联网。
/// ═══════════════════════════════════════════════════════════════════
class SendRecordStore extends ChangeNotifier {
  SendRecordStore({this.seriesId = 'A4'});

  /// 所属产品系列标识（决定目录，实现系列间隔离）。
  final String seriesId;

  /// 表结构（界面表格与 CSV 导出共用）。
  final SendRecordSchema schema = SendRecordSchema.current;

  String get _dirName => '${seriesId}SEND';

  final List<SendRound> _rounds = <SendRound>[];
  List<SendRound> get rounds => List.unmodifiable(_rounds);

  bool get isEmpty => _rounds.isEmpty;

  int _currentIndex = 0;
  int get currentIndex =>
      _currentIndex.clamp(0, _rounds.isEmpty ? 0 : _rounds.length - 1);

  SendRound? get currentRound =>
      _rounds.isEmpty ? null : _rounds[currentIndex.clamp(0, _rounds.length - 1)];

  bool _loaded = false;
  bool get loaded => _loaded;

  /// 本轮开始的配置摘要（表标题）。
  String _pendingTitle = '';

  /// 本轮是否已建表（点开始后，第一台结束才真正建表）。
  bool _pendingRoundCreated = true;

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
        final data = jsonDecode(await f.readAsString());
        if (data is Map) {
          final list = (data['rounds'] as List?) ?? const [];
          _rounds
            ..clear()
            ..addAll(list.map(
                (e) => SendRound.fromJson((e as Map).cast<String, dynamic>())));
          _currentIndex = _rounds.isEmpty ? 0 : _rounds.length - 1;
          A4Log.stage('已加载历史记录：${_rounds.length} 张表，'
              '共 ${_rounds.fold<int>(0, (s, r) => s + r.records.length)} 条');
        }
      }
    } catch (e) {
      A4Log.stage('加载历史记录失败（忽略，从空开始）: $e');
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final f = await _recordFile();
      final data = {
        'app': 'BLE_Batch_Send',
        'schema': schema.id,
        'savedAt': _nowText(),
        'rounds': _rounds.map((r) => r.toJson()).toList(),
      };
      await f.writeAsString(
          const JsonEncoder.withIndent('  ').convert(data), flush: true);
    } catch (e) {
      A4Log.stage('保存记录失败: $e');
    }
  }

  // -------------------- 轮次管理 --------------------

  /// 开始新一轮（点「开始批量下发」时调用）。
  void beginRound(String title) {
    _pendingTitle = title;
    _pendingRoundCreated = false;
  }

  SendRound _ensureRound() {
    if (!_pendingRoundCreated || _rounds.isEmpty) {
      final now = DateTime.now();
      final round = SendRound(
        id: now.millisecondsSinceEpoch.toString(),
        createdAt: _readableTime(now),
        title: _pendingTitle,
      );
      _rounds.add(round);
      _pendingRoundCreated = true;
      _currentIndex = _rounds.length - 1;
      A4Log.stage('新建第 ${_rounds.length} 张数据表（$_pendingTitle）');
      return round;
    }
    return _rounds.last;
  }

  /// 单台设备结束：写入一行记录。
  Future<void> addRecord(SendRecord record) async {
    final round = _ensureRound();
    round.records.add(record);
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

  Future<void> deleteCurrentRound() async {
    if (_rounds.isEmpty) return;
    _rounds.removeAt(currentIndex);
    if (_currentIndex >= _rounds.length) {
      _currentIndex = _rounds.isEmpty ? 0 : _rounds.length - 1;
    }
    await _save();
    notifyListeners();
  }

  Future<void> deleteAll() async {
    _rounds.clear();
    _currentIndex = 0;
    _pendingRoundCreated = true;
    await _save();
    notifyListeners();
  }

  // -------------------- CSV 导出 --------------------

  /// 导出指定表为 CSV，返回文件路径。
  Future<String?> exportRound(int index) async {
    if (_rounds.isEmpty) return null;
    final i = index.clamp(0, _rounds.length - 1);
    final round = _rounds[i];
    final csv = schema.buildCsv(round.records, title: round.title);
    final name = '${seriesId}下发记录_第${i + 1}轮_${_fileStamp()}.csv';
    return _writeCsv(name, csv);
  }

  /// 导出全部表（每张一个 CSV），返回路径列表。
  Future<List<String>> exportAll() async {
    final paths = <String>[];
    for (var i = 0; i < _rounds.length; i++) {
      final p = await exportRound(i);
      if (p != null) paths.add(p);
    }
    return paths;
  }

  Future<String?> _writeCsv(String name, String csv) async {
    try {
      final base = await _baseDir();
      final dir = Directory('${base.path}${Platform.pathSeparator}export');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      _exportDirPath = dir.path;
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      await f.writeAsString(csv, flush: true);
      A4Log.stage('CSV 已导出: ${f.path}');
      return f.path;
    } catch (e) {
      A4Log.stage('CSV 导出失败: $e');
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
