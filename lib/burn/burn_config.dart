import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 默认的 GATT 通道（Nordic UART Service）。
const String kDefaultService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
const String kDefaultWriteChar = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
const String kDefaultNotifyChar = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

/// 写入包固定头：`FF 55 AA 10 F4`，后面接 SN 的 ASCII。
const String kDefaultHeader = 'FF55AA10F4';

/// 烧录成功之后补发的结束指令（发完立刻断开）。
const String kDefaultFinish = 'FF55AA02900100';

/// 设备回包：成功 / 失败只差第 6 个字节（01 / 00）。
const String kDefaultOkReply = 'FF55AA01F401FF55AA002F';
const String kDefaultFailReply = 'FF55AA01F400FF55AA002F';

/// ═══════════════════════════════════════════════════════════════════
/// 烧录配置 —— 全局唯一，改一项就落盘，下次打开自动恢复。
///
/// 存 `<应用文档目录>/SNBURN/config.json`。
/// 两套列号共用一张表格：SN 入口看 [snCol]，HEX 入口看 [hexCol]。
/// ═══════════════════════════════════════════════════════════════════
class BurnConfig extends ChangeNotifier {
  BurnConfig._();

  static final BurnConfig instance = BurnConfig._();

  // ── 列号（0 基，1 = B 列，3 = D 列）────────────────────────────
  int snCol = 1;
  int hexCol = 3;

  // ── GATT 通道 ────────────────────────────────────────────────
  String serviceUuid = kDefaultService;
  String writeUuid = kDefaultWriteChar;
  String notifyUuid = kDefaultNotifyChar;

  // ── 指令（高级，默认写死，界面可改）──────────────────────────
  String headerHex = kDefaultHeader;
  String finishHex = kDefaultFinish;
  String okReply = kDefaultOkReply;
  String failReply = kDefaultFailReply;

  // ── 收发参数 ─────────────────────────────────────────────────
  int chunkBytes = 20; // 每包字节数（旧 App 的 Nordic UART 就是 20）
  int timeoutMs = 8000; // 等设备回包的时间
  int gapMs = 60; // 两包之间的间隔

  // ── 表格 ─────────────────────────────────────────────────────
  String tablePath = '';
  String tableName = '示例表格';

  // ── 搜索过滤（现场常用，记住上次的值）────────────────────────
  String nameKeyword = 'InnAIO';
  int minRssi = -70;

  bool _loaded = false;
  bool get loaded => _loaded;

  Future<void>? _loading;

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

  Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}SNBURN');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _file() async =>
      File('${(await _dir()).path}${Platform.pathSeparator}config.json');

  /// 数据目录绝对路径（表格副本、记录都放这里）。
  Future<String> dataDirPath() async => (await _dir()).path;

  /// 读配置。并发调用只读一次（后到的直接等前一次的结果）。
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    _loaded = true;
    try {
      final file = await _file();
      if (!await file.exists()) return;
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
      tablePath = map['tablePath'] as String? ?? tablePath;
      tableName = map['tableName'] as String? ?? tableName;
      nameKeyword = map['nameKeyword'] as String? ?? nameKeyword;
      minRssi = (map['minRssi'] as num?)?.toInt() ?? minRssi;
      notifyListeners();
    } catch (_) {
      // 配置坏了就用默认值，不要让 App 起不来
    }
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
        'tablePath': tablePath,
        'tableName': tableName,
        'nameKeyword': nameKeyword,
        'minRssi': minRssi,
      };

  Future<void> save() async {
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

  /// 指令相关全部恢复默认（指令头 / 结束指令 / 成功失败回包）。
  Future<void> resetCommands() => update((c) {
        c.headerHex = kDefaultHeader;
        c.finishHex = kDefaultFinish;
        c.okReply = kDefaultOkReply;
        c.failReply = kDefaultFailReply;
        c.chunkBytes = 20;
        c.timeoutMs = 8000;
        c.gapMs = 60;
      });
}
