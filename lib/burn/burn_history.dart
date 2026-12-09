import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'burn_config.dart';
import 'burn_mode.dart';
import 'burn_protocol.dart';

/// 一条烧录记录。
class BurnRecord {
  BurnRecord({
    required this.key,
    required this.code,
    required this.mode,
    required this.time,
  });

  /// 判重键：`模式 + 归一化后的码`。
  final String key;

  /// 原始码（SN 或 hex）。
  final String code;

  /// 用哪种烧录方式。
  final String mode;

  /// 可读时间。
  final String time;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'code': code,
        'mode': mode,
        'time': time,
      };

  static BurnRecord fromJson(Map<String, dynamic> map) => BurnRecord(
        key: map['key'] as String? ?? '',
        code: map['code'] as String? ?? '',
        mode: map['mode'] as String? ?? '',
        time: map['time'] as String? ?? '',
      );
}

/// ═══════════════════════════════════════════════════════════════════
/// 烧录记录 —— 「烧过的码不再重复烧」的依据，也是现场的凭证。
///
/// 存 `<应用文档目录>/SNBURN/history.json`，最多留 5000 条（够一整批）。
/// 表格里已烧过的行会标灰，删掉记录才能重烧。
/// ═══════════════════════════════════════════════════════════════════
class BurnHistory extends ChangeNotifier {
  BurnHistory._();

  static final BurnHistory instance = BurnHistory._();

  static const int _maxKeep = 5000;

  /// 最新在前。
  final List<BurnRecord> records = <BurnRecord>[];

  final Set<String> _burnedKeys = <String>{};

  Future<void>? _loading;

  bool isBurned(String key) => _burnedKeys.contains(key);

  /// 这个码在当前系列里是否已经烧过。
  ///
  /// **同一系列内 SN / HEX 共享**：SN 烧过第 10 行，切到 HEX 也认这行已烧。
  bool isCodeBurned(String code) => isBurned(keyOf(code));

  /// 判重键：`系列:归一化后的码`（不带模式 —— SN/HEX 共用进度；
  /// 带系列 —— 两个系列烧同样的码互不影响）。
  static String keyOf(String code) =>
      '${BurnConfig.instance.seriesId}:${BurnProtocol.normalizeCode(code)}';

  /// 当前系列的记录（列表页只显示自己的，两个系列不串）。
  List<BurnRecord> get seriesRecords {
    final prefix = '${BurnConfig.instance.seriesId}:';
    return records.where((r) => r.key.startsWith(prefix)).toList();
  }

  /// 当前系列最近一次烧成功的码（续烧定位用）。
  ///
  /// 表格烧录靠它「上次烧到第 10 行，这次直接从第 11 行开始」。
  String? lastBurnedCode() {
    final prefix = '${BurnConfig.instance.seriesId}:';
    for (final r in records) {
      if (r.key.startsWith(prefix)) return r.code;
    }
    return null;
  }

  static String nowText() {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  Future<void> loadIfNeeded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return;
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          final rec = BurnRecord.fromJson(item);
          if (rec.key.isEmpty) continue;
          // 老版本键是 `系列:模式:码`（三段），迁移成 `系列:码`，
          // 免得升级后以前烧过的行又变回「可烧」
          final migrated = _migrateKey(rec);
          records.add(migrated);
          _burnedKeys.add(migrated.key);
        }
      }
      notifyListeners();
    } catch (_) {
      // 记录坏了就当没有，别让 App 起不来
    }
  }

  /// 记一笔成功烧录（失败的不记，避免现场误以为烧过了）。
  Future<void> markBurned(BurnMode mode, String code) async {
    final key = keyOf(code);
    if (_burnedKeys.contains(key)) return;
    _burnedKeys.add(key);
    records.insert(
      0,
      BurnRecord(key: key, code: code, mode: mode.shortLabel, time: nowText()),
    );
    if (records.length > _maxKeep) {
      final drop = records.sublist(_maxKeep);
      records.removeRange(_maxKeep, records.length);
      for (final r in drop) {
        _burnedKeys.remove(r.key);
      }
    }
    notifyListeners();
    await _save();
  }

  /// 删一条记录（删完这个码就能重烧）。
  Future<void> remove(String key) async {
    records.removeWhere((r) => r.key == key);
    _burnedKeys.remove(key);
    notifyListeners();
    await _save();
  }

  /// 清空**当前系列**的记录（另一个系列的记录不动）。
  Future<void> clear() async {
    final prefix = '${BurnConfig.instance.seriesId}:';
    records.removeWhere((r) {
      if (!r.key.startsWith(prefix)) return false;
      _burnedKeys.remove(r.key);
      return true;
    });
    notifyListeners();
    await _save();
  }

  /// 老格式键（`系列:模式:码`）→ 新格式（`系列:码`）。
  static BurnRecord _migrateKey(BurnRecord r) {
    final parts = r.key.split(':');
    if (parts.length < 3) return r;
    final fixed = '${parts.first}:${parts.sublist(2).join(':')}';
    if (fixed == r.key) return r;
    return BurnRecord(
      key: fixed,
      code: r.code,
      mode: r.mode,
      time: r.time,
    );
  }

  Future<File> _file() async {
    final dir = await BurnConfig.instance.dataDirPath();
    return File('$dir${Platform.pathSeparator}history.json');
  }

  Future<void> _save() async {
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode(records.map((r) => r.toJson()).toList()),
      );
    } catch (_) {
      // 落盘失败不影响本次烧录
    }
  }
}
