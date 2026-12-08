import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../util/a4_log.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 相机扫码输入页的配置仓库（按产品系列隔离持久化）
///
/// 存放位置：`<应用文档目录>/<系列>OTA/scaninput.json`
/// （A4 → A4OTA，与黑白名单 / 数据记录同目录，卸载 App 才会清空）。
///
/// 默认值（用户要求）：
/// - 自动扫描（连续扫描）默认 **打开**；
/// - 防止重复默认 **打开**；
/// - 加前缀 / 加后缀 / 删除前面 / 删除后面默认 **不勾选**（空 / 0）；
/// - 连续扫描间隔默认 **600 毫秒**。
/// ═══════════════════════════════════════════════════════════════════
class ScanInputStore extends ChangeNotifier {
  ScanInputStore({this.seriesId = 'A4'});

  /// 所属产品系列标识（与 RecordStore / CodeListStore 同口径）。
  final String seriesId;

  String get _dirName => seriesId == 'A4' ? 'A4OTA' : '${seriesId}OTA';

  // -------------------- 状态 --------------------

  bool _loaded = false;
  bool get loaded => _loaded;

  /// 自动扫描（连续扫描）：进入扫码页即开始识别，扫到一台后按间隔继续下一台。
  /// 关闭时：每按一次「扫一扫」主动识别一次。
  bool _autoScan = true;
  bool get autoScan => _autoScan;

  /// 防止重复：已扫过的码再次出现只震动提醒，不重复加入。
  bool _preventDuplicate = true;
  bool get preventDuplicate => _preventDuplicate;

  /// 扫码个数上限（0 = 不限；默认 10，与设备数量上限一致）。
  int _scanCount = 10;
  int get scanCount => _scanCount;

  /// 过滤固定前缀：非空时，只有以该前缀开头的码才被接受。
  String _prefixFilter = '';
  String get prefixFilter => _prefixFilter;

  /// 加前缀（启用后把 [addPrefixText] 拼在每个码前面）。
  bool _addPrefixEnabled = false;
  bool get addPrefixEnabled => _addPrefixEnabled;
  String _addPrefixText = '';
  String get addPrefixText => _addPrefixText;

  /// 加后缀（启用后把 [addSuffixText] 拼在每个码后面）。
  bool _addSuffixEnabled = false;
  bool get addSuffixEnabled => _addSuffixEnabled;
  String _addSuffixText = '';
  String get addSuffixText => _addSuffixText;

  /// 删除前面 N 个字符。
  bool _deleteFrontEnabled = false;
  bool get deleteFrontEnabled => _deleteFrontEnabled;
  int _deleteFrontCount = 0;
  int get deleteFrontCount => _deleteFrontCount;

  /// 删除后面 N 个字符。
  bool _deleteBackEnabled = false;
  bool get deleteBackEnabled => _deleteBackEnabled;
  int _deleteBackCount = 0;
  int get deleteBackCount => _deleteBackCount;

  /// 连续扫描间隔（毫秒）：扫到一台后停多久再继续识别下一台，
  /// 避免同一张码被识别两次；也给人挪开码的时间。
  int _intervalMs = 600;
  int get intervalMs => _intervalMs;

  // -------------------- 编辑（UI 调用，setter 自动落盘）--------------------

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
  void set deleteBackCount(int v) => _set(() => _deleteBackCount = v < 0 ? 0 : v);

  void set intervalMs(int v) =>
      _set(() => _intervalMs = v.clamp(100, 5000).toInt());

  void _set(VoidCallback mutate) {
    mutate();
    notifyListeners();
    unawaited(_save());
  }

  // -------------------- 处理 --------------------

  /// 对扫到的原始码做文本处理：
  /// 删除前面 N 字符 → 删除后面 N 字符 → 加前缀 → 加后缀。
  String transform(String raw) {
    var s = raw.trim();
    if (_deleteFrontEnabled && _deleteFrontCount > 0) {
      s = s.length > _deleteFrontCount
          ? s.substring(_deleteFrontCount)
          : '';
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

  /// 原始码是否通过前缀过滤（前缀为空 = 全部通过）。
  bool passesFilter(String raw) {
    if (_prefixFilter.isEmpty) return true;
    return raw.trim().startsWith(_prefixFilter);
  }

  // -------------------- 落盘 --------------------

  File? _cacheFile;

  Future<File> _file() async {
    if (_cacheFile != null) return _cacheFile!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}$_dirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheFile = File('${dir.path}${Platform.pathSeparator}scaninput.json');
    return _cacheFile!;
  }

  /// 进入扫码页时调用：恢复上次的扫码配置（首次运行用默认值）。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString());
        if (data is Map) {
          _autoScan = data['autoScan'] is bool ? data['autoScan'] as bool : _autoScan;
          _preventDuplicate = data['preventDuplicate'] is bool
              ? data['preventDuplicate'] as bool
              : _preventDuplicate;
          _scanCount =
              data['scanCount'] is num ? (data['scanCount'] as num).toInt() : _scanCount;
          _prefixFilter = data['prefixFilter'] is String
              ? data['prefixFilter'] as String
              : _prefixFilter;
          _addPrefixEnabled = data['addPrefixEnabled'] is bool
              ? data['addPrefixEnabled'] as bool
              : _addPrefixEnabled;
          _addPrefixText = data['addPrefixText'] is String
              ? data['addPrefixText'] as String
              : _addPrefixText;
          _addSuffixEnabled = data['addSuffixEnabled'] is bool
              ? data['addSuffixEnabled'] as bool
              : _addSuffixEnabled;
          _addSuffixText = data['addSuffixText'] is String
              ? data['addSuffixText'] as String
              : _addSuffixText;
          _deleteFrontEnabled = data['deleteFrontEnabled'] is bool
              ? data['deleteFrontEnabled'] as bool
              : _deleteFrontEnabled;
          _deleteFrontCount = data['deleteFrontCount'] is num
              ? (data['deleteFrontCount'] as num).toInt()
              : _deleteFrontCount;
          _deleteBackEnabled = data['deleteBackEnabled'] is bool
              ? data['deleteBackEnabled'] as bool
              : _deleteBackEnabled;
          _deleteBackCount = data['deleteBackCount'] is num
              ? (data['deleteBackCount'] as num).toInt()
              : _deleteBackCount;
          _intervalMs = data['intervalMs'] is num
              ? (data['intervalMs'] as num).toInt()
              : _intervalMs;
          A4Log.stage('🎛️ [$seriesId] 扫码配置已恢复（自动扫描=$_autoScan）');
        }
      }
    } catch (e) {
      A4Log.stage('⚠️ [$seriesId] 读取扫码配置失败（按默认值处理）: $e');
    }
    notifyListeners();
  }

  /// 写盘串行化：并发写同一 JSON 可能写坏文件，排队依次写。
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
          'app': 'A4_Batch_OTA',
          'series': seriesId,
          'savedAt': DateTime.now().toIso8601String(),
          'autoScan': _autoScan,
          'preventDuplicate': _preventDuplicate,
          'scanCount': _scanCount,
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
      A4Log.stage('⚠️ [$seriesId] 保存扫码配置失败: $e');
    }
  }
}
