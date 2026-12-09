import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 扫码配置仓库（持久化到应用文档目录 scaninput.json）。
///
/// 默认值：自动扫描开、防重复开、扫码个数 10、间隔 600ms、码文本处理全关。
/// 扫码个数设为 1 时，扫码页扫到第一个码会自动返回（无需点确定）。
class ScanInputStore extends ChangeNotifier {
  ScanInputStore({this.seriesId = 'demo'});

  final String seriesId;

  String get _dirName => '${seriesId}Scan';

  bool _loaded = false;
  bool get loaded => _loaded;

  bool _autoScan = true;
  bool get autoScan => _autoScan;

  bool _preventDuplicate = true;
  bool get preventDuplicate => _preventDuplicate;

  /// 0 = 不限；1 = 扫到即自动返回；>1 = 扫够或点确定后返回多行。
  ///
  /// 默认 1（SN 烧录是一台一台来，扫一个就走）。
  int _scanCount = 1;
  int get scanCount => _scanCount;

  String _prefixFilter = '';
  String get prefixFilter => _prefixFilter;

  bool _addPrefixEnabled = false;
  bool get addPrefixEnabled => _addPrefixEnabled;
  String _addPrefixText = '';
  String get addPrefixText => _addPrefixText;

  bool _addSuffixEnabled = false;
  bool get addSuffixEnabled => _addSuffixEnabled;
  String _addSuffixText = '';
  String get addSuffixText => _addSuffixText;

  bool _deleteFrontEnabled = false;
  bool get deleteFrontEnabled => _deleteFrontEnabled;
  int _deleteFrontCount = 0;
  int get deleteFrontCount => _deleteFrontCount;

  bool _deleteBackEnabled = false;
  bool get deleteBackEnabled => _deleteBackEnabled;
  int _deleteBackCount = 0;
  int get deleteBackCount => _deleteBackCount;

  int _intervalMs = 600;
  int get intervalMs => _intervalMs;

  void set autoScan(bool v) => _set(() => _autoScan = v);
  void set preventDuplicate(bool v) => _set(() => _preventDuplicate = v);
  void set scanCount(int v) => _set(() => _scanCount = v < 0 ? 0 : v);
  void set prefixFilter(String v) => _set(() => _prefixFilter = v.trim());
  void set addPrefixEnabled(bool v) => _set(() => _addPrefixEnabled = v);
  void set addPrefixText(String v) => _set(() => _addPrefixText = v);
  void set addSuffixEnabled(bool v) => _set(() => _addSuffixEnabled = v);
  void set addSuffixText(String v) => _set(() => _addSuffixText = v);
  void set deleteFrontEnabled(bool v) => _set(() => _deleteFrontEnabled = v);
  void set deleteFrontCount(int v) =>
      _set(() => _deleteFrontCount = v < 0 ? 0 : v);
  void set deleteBackEnabled(bool v) => _set(() => _deleteBackEnabled = v);
  void set deleteBackCount(int v) =>
      _set(() => _deleteBackCount = v < 0 ? 0 : v);
  void set intervalMs(int v) =>
      _set(() => _intervalMs = v.clamp(100, 5000).toInt());

  void _set(VoidCallback mutate) {
    mutate();
    notifyListeners();
    unawaited(_save());
  }

  /// 码文本处理：删前 N → 删后 N → 加前缀 → 加后缀。
  String transform(String raw) {
    var s = raw.trim();
    if (_deleteFrontEnabled && _deleteFrontCount > 0) {
      s = s.length > _deleteFrontCount ? s.substring(_deleteFrontCount) : '';
    }
    if (_deleteBackEnabled && _deleteBackCount > 0) {
      s = s.length > _deleteBackCount
          ? s.substring(0, s.length - _deleteBackCount)
          : '';
    }
    if (_addPrefixEnabled && _addPrefixText.isNotEmpty) {
      s = '$_addPrefixText$s';
    }
    if (_addSuffixEnabled && _addSuffixText.isNotEmpty) {
      s = '$s$_addSuffixText';
    }
    return s;
  }

  bool passesFilter(String raw) {
    if (_prefixFilter.isEmpty) return true;
    return raw.trim().startsWith(_prefixFilter);
  }

  File? _cacheFile;

  Future<File> _file() async {
    if (_cacheFile != null) return _cacheFile!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}$_dirName');
    if (!await dir.exists()) await dir.create(recursive: true);
    _cacheFile = File('${dir.path}${Platform.pathSeparator}scaninput.json');
    return _cacheFile!;
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString());
        if (data is Map) {
          _autoScan = data['autoScan'] is bool ? data['autoScan'] : _autoScan;
          _preventDuplicate = data['preventDuplicate'] is bool
              ? data['preventDuplicate']
              : _preventDuplicate;
          _scanCount = data['scanCount'] is num
              ? (data['scanCount'] as num).toInt()
              : _scanCount;
          // 旧版本默认是 10，升级后不带走这个默认值（现场一直以为是 bug）
          if (data['countDefaultV2'] != true && _scanCount == 10) {
            _scanCount = 1;
          }
          _prefixFilter = data['prefixFilter'] is String
              ? data['prefixFilter']
              : _prefixFilter;
          _addPrefixEnabled = data['addPrefixEnabled'] is bool
              ? data['addPrefixEnabled']
              : _addPrefixEnabled;
          _addPrefixText = data['addPrefixText'] is String
              ? data['addPrefixText']
              : _addPrefixText;
          _addSuffixEnabled = data['addSuffixEnabled'] is bool
              ? data['addSuffixEnabled']
              : _addSuffixEnabled;
          _addSuffixText = data['addSuffixText'] is String
              ? data['addSuffixText']
              : _addSuffixText;
          _deleteFrontEnabled = data['deleteFrontEnabled'] is bool
              ? data['deleteFrontEnabled']
              : _deleteFrontEnabled;
          _deleteFrontCount = data['deleteFrontCount'] is num
              ? (data['deleteFrontCount'] as num).toInt()
              : _deleteFrontCount;
          _deleteBackEnabled = data['deleteBackEnabled'] is bool
              ? data['deleteBackEnabled']
              : _deleteBackEnabled;
          _deleteBackCount = data['deleteBackCount'] is num
              ? (data['deleteBackCount'] as num).toInt()
              : _deleteBackCount;
          _intervalMs = data['intervalMs'] is num
              ? (data['intervalMs'] as num).toInt()
              : _intervalMs;
          debugPrint('[扫码模块] 配置已恢复（自动扫描=$_autoScan，个数=$_scanCount）');
        }
      }
    } catch (e) {
      debugPrint('[扫码模块] 读取配置失败（用默认值）: $e');
    }
    notifyListeners();
  }

  Future<void> _writeLock = Future<void>.value();

  Future<void> _save() {
    _writeLock = _writeLock.then((_) => _doSave());
    return _writeLock;
  }

  Future<void> _doSave() async {
    try {
      final f = await _file();
      await f.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'series': seriesId,
          'savedAt': DateTime.now().toIso8601String(),
          'autoScan': _autoScan,
          'preventDuplicate': _preventDuplicate,
          'scanCount': _scanCount,
          'countDefaultV2': true,
          'prefixFilter': _prefixFilter,
          'addPrefixEnabled': _addPrefixEnabled,
          'addPrefixText': _addPrefixText,
          'addSuffixEnabled': _addSuffixEnabled,
          'addSuffixText': _addSuffixText,
          'deleteFrontEnabled': _deleteFrontEnabled,
          'deleteFrontCount': _deleteFrontCount,
          'deleteBackEnabled': _deleteBackEnabled,
          'deleteBackCount': _deleteBackCount,
          'intervalMs': _intervalMs,
        }),
        flush: true,
      );
    } catch (e) {
      debugPrint('[扫码模块] 保存配置失败: $e');
    }
  }
}
