import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../util/a4_log.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 黑名单 / 白名单仓库（按产品系列隔离持久化）
///
/// - **黑名单**：启用后，扫码输入里出现的 SM 码若在名单内 → 拦截，不升级；
/// - **白名单**：启用后，扫码输入里的 SM 码**不在名单内** → 拦截，不升级；
/// - 两者都不启用时（默认），用户想扫什么就扫什么，不做任何限制。
///
/// **按系列隔离**：每个系列一份独立文件，互不可见——
///   - A4  → `<应用文档目录>/A4OTA/codelists.json`（与数据记录同目录）
///   - 其它 → `<应用文档目录>/<系列id>OTA/codelists.json`
///   A 系列的黑名单绝不会跑到 B 系列头上。卸载 App 才会清空。
///
/// 规模设计：白名单可能达 **10 万条**——
///   - 内存用 [Set]（HashSet）做查询，拦截判断 O(1)，10 万条只占几 MB；
///   - 展示用 ListView.builder 懒加载（见 whitelist_page.dart），不全量渲染；
///   - 落盘在「确定」时一次写完（JSON 2~3MB，毫秒级），不在编辑中频繁写盘。
/// ═══════════════════════════════════════════════════════════════════
class CodeListStore extends ChangeNotifier {
  CodeListStore({this.seriesId = 'A4'});

  /// 所属产品系列标识（与 RecordStore 同口径：'A4'、'R4_5'、'T11'…）。
  final String seriesId;

  String get _dirName => seriesId == 'A4' ? 'A4OTA' : '${seriesId}OTA';

  // -------------------- 状态 --------------------

  bool _loaded = false;
  bool get loaded => _loaded;

  /// 黑名单启用开关（默认 false）。
  bool _blacklistEnabled = false;
  bool get blacklistEnabled => _blacklistEnabled;

  /// 白名单启用开关（默认 false）。
  bool _whitelistEnabled = false;
  bool get whitelistEnabled => _whitelistEnabled;

  /// 黑名单码表（展示顺序 = 用户输入顺序，已去重去空白）。
  final List<String> _blacklist = <String>[];
  List<String> get blacklistCodes => List.unmodifiable(_blacklist);

  /// 白名单码表（展示顺序 = 导入顺序，已去重去空白）。
  final List<String> _whitelist = <String>[];
  List<String> get whitelistCodes => List.unmodifiable(_whitelist);

  /// 查询索引（与上面两个列表同步重建）。
  Set<String> _blackIndex = <String>{};
  Set<String> _whiteIndex = <String>{};

  int get blacklistCount => _blacklist.length;
  int get whitelistCount => _whitelist.length;

  // -------------------- 判定 --------------------

  /// 规范化一行码：去空白、去重、丢空行。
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

  /// [sn] 是否被当前启用的规则拦截。
  /// 返回 null = 放行；非 null = 拦截原因（直接用于界面提示）。
  ///
  /// 优先级：**黑名单优先**。同一个码同时出现在黑名单和白名单里时，
  /// 一律按黑名单处理（拦截），白名单不会把它救回来。
  String? blockReasonFor(String sn) {
    final key = sn.trim();
    if (_blacklistEnabled && _blackIndex.contains(key)) {
      final alsoWhite = _whiteIndex.contains(key);
      return '黑名单拦截（第 ${_blacklist.indexOf(key) + 1} 条'
          '${alsoWhite ? '，黑白重复以黑名单为准' : ''}）';
    }
    if (_whitelistEnabled && !_whiteIndex.contains(key)) {
      return '不在白名单（白名单共 ${_whitelist.length} 条）';
    }
    return null;
  }

  /// 该码是否在黑名单码表里（不看启用开关，只看数据）。
  bool blacklistContains(String sn) => _blackIndex.contains(sn.trim());

  /// 该码是否在白名单码表里（不看启用开关，只看数据）。
  bool whitelistContains(String sn) => _whiteIndex.contains(sn.trim());

  // -------------------- 编辑（UI 调用）--------------------

  /// 覆写黑名单（确定对话框时调用）。空列表 = 清空名单。
  void setBlacklist(Iterable<String> lines) {
    _blacklist
      ..clear()
      ..addAll(normalizeLines(lines));
    _blackIndex = _blacklist.toSet();
    notifyListeners();
    unawaited(_save());
  }

  /// 覆写白名单（白名单页确定时调用）。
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

  // -------------------- 落盘 --------------------

  File? _cacheFile;

  Future<File> _file() async {
    if (_cacheFile != null) return _cacheFile!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}$_dirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheFile = File('${dir.path}${Platform.pathSeparator}codelists.json');
    return _cacheFile!;
  }

  /// App 进入系列页时调用：恢复上次的名单（首次运行 = 全空 + 不启用）。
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
          A4Log.stage('📋 [$seriesId] 黑白名单已恢复：黑名单 ${_blacklist.length} 条'
              '（${_blacklistEnabled ? "启用" : "未启用"}），'
              '白名单 ${_whitelist.length} 条'
              '（${_whitelistEnabled ? "启用" : "未启用"}）');
        }
      }
    } catch (e) {
      A4Log.stage('⚠️ [$seriesId] 读取黑白名单失败（按空名单处理）: $e');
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
          'blacklistEnabled': _blacklistEnabled,
          'whitelistEnabled': _whitelistEnabled,
          'blacklist': _blacklist,
          'whitelist': _whitelist,
        }),
        flush: true,
      );
    } catch (e) {
      A4Log.stage('⚠️ [$seriesId] 保存黑白名单失败: $e');
    }
  }

  @override
  void dispose() {
    _blackIndex = const <String>{};
    _whiteIndex = const <String>{};
    super.dispose();
  }
}
