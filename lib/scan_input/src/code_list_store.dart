import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 黑名单 / 白名单仓库（持久化到应用文档目录 codelists.json）。
///
/// - 黑名单启用后，名单内的码被拦截；
/// - 白名单启用后，不在名单内的码被拦截；
/// - 黑名单优先。两者都不启用 = 不限制。
class CodeListStore extends ChangeNotifier {
  CodeListStore({this.seriesId = 'demo'});

  final String seriesId;

  String get _dirName => '${seriesId}Scan';

  bool _loaded = false;
  bool get loaded => _loaded;

  bool _blacklistEnabled = false;
  bool get blacklistEnabled => _blacklistEnabled;

  bool _whitelistEnabled = false;
  bool get whitelistEnabled => _whitelistEnabled;

  final List<String> _blacklist = <String>[];
  List<String> get blacklistCodes => List.unmodifiable(_blacklist);

  final List<String> _whitelist = <String>[];
  List<String> get whitelistCodes => List.unmodifiable(_whitelist);

  Set<String> _blackIndex = <String>{};
  Set<String> _whiteIndex = <String>{};

  int get blacklistCount => _blacklist.length;
  int get whitelistCount => _whitelist.length;

  static List<String> normalizeLines(Iterable<String> lines) {
    final out = <String>[];
    final seen = <String>{};
    for (final raw in lines) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      if (seen.add(t)) out.add(t);
    }
    return out;
  }

  /// 返回 null = 放行；非 null = 拦截原因。黑名单优先。
  String? blockReasonFor(String code) {
    final key = code.trim();
    if (_blacklistEnabled && _blackIndex.contains(key)) {
      final both = _whitelistEnabled && _whiteIndex.contains(key);
      return '黑名单拦截${both ? '（黑白重复，以黑名单为准）' : ''}';
    }
    if (_whitelistEnabled && !_whiteIndex.contains(key)) {
      return '不在白名单（共 $_whitelist.length 条）';
    }
    return null;
  }

  void setBlacklist(Iterable<String> lines) {
    _blacklist
      ..clear()
      ..addAll(normalizeLines(lines));
    _blackIndex = _blacklist.toSet();
    notifyListeners();
    unawaited(_save());
  }

  void setWhitelist(Iterable<String> lines) {
    _whitelist
      ..clear()
      ..addAll(normalizeLines(lines));
    _whiteIndex = _whitelist.toSet();
    notifyListeners();
    unawaited(_save());
  }

  void setBlacklistEnabled(bool v) {
    if (_blacklistEnabled == v) return;
    _blacklistEnabled = v;
    notifyListeners();
    unawaited(_save());
  }

  void setWhitelistEnabled(bool v) {
    if (_whitelistEnabled == v) return;
    _whitelistEnabled = v;
    notifyListeners();
    unawaited(_save());
  }

  File? _cacheFile;

  Future<File> _file() async {
    if (_cacheFile != null) return _cacheFile!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}$_dirName');
    if (!await dir.exists()) await dir.create(recursive: true);
    _cacheFile = File('${dir.path}${Platform.pathSeparator}codelists.json');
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
          _blacklistEnabled = data['blacklistEnabled'] == true;
          _whitelistEnabled = data['whitelistEnabled'] == true;
          _blacklist
            ..clear()
            ..addAll(normalizeLines(
                ((data['blacklist'] as List?) ?? const []).cast<String>()));
          _whitelist
            ..clear()
            ..addAll(normalizeLines(
                ((data['whitelist'] as List?) ?? const []).cast<String>()));
          _blackIndex = _blacklist.toSet();
          _whiteIndex = _whitelist.toSet();
          debugPrint('[扫码模块] 名单已恢复：黑 ${_blacklist.length} 条'
              '（${_blacklistEnabled ? "启用" : "关"}），'
              '白 ${_whitelist.length} 条（${_whitelistEnabled ? "启用" : "关"}）');
        }
      }
    } catch (e) {
      debugPrint('[扫码模块] 读取名单失败（按空名单）: $e');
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
          'blacklistEnabled': _blacklistEnabled,
          'whitelistEnabled': _whitelistEnabled,
          'blacklist': _blacklist,
          'whitelist': _whitelist,
        }),
        flush: true,
      );
    } catch (e) {
      debugPrint('[扫码模块] 保存名单失败: $e');
    }
  }

  @override
  void dispose() {
    _blackIndex = const <String>{};
    _whiteIndex = const <String>{};
    super.dispose();
  }
}
