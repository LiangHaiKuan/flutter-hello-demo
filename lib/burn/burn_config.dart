import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../series/series_profile.dart';

/// 默认的 GATT 通道（Nordic UART Service）。
const String kDefaultService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
const String kDefaultWriteChar = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
const String kDefaultNotifyChar = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

/// ═══════════════════════════════════════════════════════════════════
/// 烧录配置 —— **按系列各存一份**，两个系列互不影响。
///
/// 进某个系列时先 `activate(profile.id, profile.spec)`：
///   1. 把上一个系列的改动落盘；
///   2. 用这个系列的默认值铺一遍；
///   3. 读 `config_<系列>.json` 覆盖（如果有）。
///
/// 存 `<应用文档目录>/SNBURN/config_<系列>.json`。
/// 因此「自营的列号 / 指令」和「T11 的列号 / 指令」永远各是各的。
/// ═══════════════════════════════════════════════════════════════════
class BurnConfig extends ChangeNotifier {
  BurnConfig._();

  static final BurnConfig instance = BurnConfig._();

  /// 当前生效的系列 id（空 = 还没激活）。
  String seriesId = '';

  /// 当前系列的烧录规格（只读，不入盘）。
  SeriesSpec spec = SeriesSpec.own;

  // ── 列号（0 基，1 = B 列，3 = D 列，5 = F 列）──────────────────
  int snCol = 1;
  int hexCol = 3;

  // ── GATT 通道 ────────────────────────────────────────────────
  String serviceUuid = kDefaultService;
  String writeUuid = kDefaultWriteChar;
  String notifyUuid = kDefaultNotifyChar;

  // ── 指令（高级，默认来自系列规格，界面可改）──────────────────
  String headerHex = '';
  String finishHex = '';
  String okReply = '';
  String failReply = '';

  // ── 收发参数 ─────────────────────────────────────────────────
  int chunkBytes = 20;
  int timeoutMs = 8000;
  int gapMs = 60;
  int minWaitMs = 0;

  // ── 表格 ─────────────────────────────────────────────────────
  String tablePath = '';
  String tableName = '示例表格';

  // ── 搜索过滤 ─────────────────────────────────────────────────
  String nameKeyword = '';
  int minRssi = -70;

  bool _loaded = false;
  bool get loaded => _loaded;

  Future<void>? _activating;

  /// 表格列表里显示的那一列（来自系列规格，不入盘）。
  int get displayCol => spec.displayCol;

  /// 列字母 → 0 基下标（`B` → 1，`AA` → 26），非法返回 -1。
  static int letterToIndex(String letter) {
    final s = letter.trim().toUpperCase();
    if (s.isEmpty || !RegExp(r'^[A-Z]{1,2}$').hasMatch(s)) return -1;
    var idx = 0;
    for (var i = 0; i < s.length; i++) {
      idx = idx * 26 + (s.codeUnitAt(i) - 64);
    }
    return idx - 1;
  }

  /// 0 基下标 → 列字母。
  static String indexToLetter(int index) {
    if (index < 0) return '';
    var n = index + 1;
    var s = '';
    while (n > 0) {
      final m = (n - 1) % 26;
      s = String.fromCharCode(65 + m) + s;
      n = (n - 1) ~/ 26;
    }
    return s;
  }

  String get snColLetter => indexToLetter(snCol);
  String get hexColLetter => indexToLetter(hexCol);
  String get displayColLetter => indexToLetter(displayCol);

  Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}SNBURN');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _file() async => File(
      '${(await _dir()).path}${Platform.pathSeparator}config_$seriesId.json');

  /// 数据目录绝对路径（表格副本、记录都放这里）。
  Future<String> dataDirPath() async => (await _dir()).path;

  /// 本系列的表格副本文件名（两系列各存各的；扩展名按导入文件走）。
  String tableFileNameFor(String ext) =>
      'table_$seriesId${ext.isEmpty ? '.csv' : ext}';

  String get tableFileName => tableFileNameFor('.csv');

  /// 激活某个系列：切配置 + 读盘。同一个系列重复调用只做一次。
  Future<void> activate(String id, SeriesSpec seriesSpec) {
    if (_loaded && seriesId == id) return Future<void>.value();
    final running = _activating;
    if (running != null && seriesId == id) return running;
    return _activating = _doActivate(id, seriesSpec);
  }

  Future<void> _doActivate(String id, SeriesSpec seriesSpec) async {
    // 1) 先落盘上一个系列
    if (seriesId.isNotEmpty && seriesId != id) await save();

    seriesId = id;
    spec = seriesSpec;
    _applyDefaults(seriesSpec);

    // 2) 读这个系列自己的配置文件
    try {
      final file = await _file();
      if (await file.exists()) {
        final map = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        snCol = (map['snCol'] as num?)?.toInt() ?? snCol;
        hexCol = (map['hexCol'] as num?)?.toInt() ?? hexCol;
        serviceUuid = map['serviceUuid'] as String? ?? serviceUuid;
        writeUuid = map['writeUuid'] as String? ?? writeUuid;
        notifyUuid = map['notifyUuid'] as String? ?? notifyUuid;
        headerHex = map['headerHex'] as String? ?? headerHex;
        finishHex = map['finishHex'] as String? ?? finishHex;
        okReply = map['okReply'] as String? ?? okReply;
        failReply = map['failReply'] as String? ?? failReply;
        chunkBytes = (map['chunkBytes'] as num?)?.toInt() ?? chunkBytes;
        timeoutMs = (map['timeoutMs'] as num?)?.toInt() ?? timeoutMs;
        gapMs = (map['gapMs'] as num?)?.toInt() ?? gapMs;
        minWaitMs = (map['minWaitMs'] as num?)?.toInt() ?? minWaitMs;
        tablePath = map['tablePath'] as String? ?? tablePath;
        tableName = map['tableName'] as String? ?? tableName;
        nameKeyword = map['nameKeyword'] as String? ?? nameKeyword;
        minRssi = (map['minRssi'] as num?)?.toInt() ?? minRssi;
      }
    } catch (_) {
      // 配置坏了就用默认值，不要让 App 起不来
    }
    _loaded = true;
    notifyListeners();
  }

  /// 用系列规格铺默认值。
  void _applyDefaults(SeriesSpec s) {
    snCol = s.snCol;
    hexCol = s.hexCol;
    serviceUuid = kDefaultService;
    writeUuid = kDefaultWriteChar;
    notifyUuid = kDefaultNotifyChar;
    headerHex = s.headerHex;
    finishHex = s.finishHex;
    okReply = s.okReply;
    failReply = s.failReply;
    chunkBytes = s.chunkBytes;
    timeoutMs = s.timeoutMs;
    gapMs = s.gapMs;
    minWaitMs = s.minWaitMs;
    tablePath = '';
    tableName = '示例表格';
    nameKeyword = s.nameKeyword;
    minRssi = s.minRssi;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'snCol': snCol,
        'hexCol': hexCol,
        'serviceUuid': serviceUuid,
        'writeUuid': writeUuid,
        'notifyUuid': notifyUuid,
        'headerHex': headerHex,
        'finishHex': finishHex,
        'okReply': okReply,
        'failReply': failReply,
        'chunkBytes': chunkBytes,
        'timeoutMs': timeoutMs,
        'gapMs': gapMs,
        'minWaitMs': minWaitMs,
        'tablePath': tablePath,
        'tableName': tableName,
        'nameKeyword': nameKeyword,
        'minRssi': minRssi,
      };

  Future<void> save() async {
    if (seriesId.isEmpty) return;
    try {
      final file = await _file();
      await file.writeAsString(jsonEncode(toJson()));
    } catch (_) {
      // 落盘失败不影响本次使用，静默
    }
  }

  /// 改一项就通知 + 落盘。
  Future<void> update(void Function(BurnConfig c) change) async {
    change(this);
    notifyListeners();
    await save();
  }

  /// 服务/特征恢复默认（Nordic UART）。
  Future<void> resetUuids() => update((c) {
        c.serviceUuid = kDefaultService;
        c.writeUuid = kDefaultWriteChar;
        c.notifyUuid = kDefaultNotifyChar;
      });

  /// 指令相关恢复本系列的默认值。
  Future<void> resetCommands() => update((c) {
        c.headerHex = spec.headerHex;
        c.finishHex = spec.finishHex;
        c.okReply = spec.okReply;
        c.failReply = spec.failReply;
        c.chunkBytes = spec.chunkBytes;
        c.timeoutMs = spec.timeoutMs;
        c.gapMs = spec.gapMs;
        c.minWaitMs = spec.minWaitMs;
      });
}
