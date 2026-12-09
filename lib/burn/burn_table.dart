import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import '../series/series_profile.dart';
import 'burn_config.dart';
import 'burn_mode.dart';
import 'burn_protocol.dart';

/// 内置示例表格：让 App 装完就能点开看格式（真实现场用「导入表格」）。
///
/// 列约定（两系列共用一张表，各取各的列）：
///   A 序号 / B 码 / C 备注 / D 整包(自营 HEX 列) / E 说明 / F 整包(T11 列)
const String kSampleTableCsv = '''
序号,码,备注,HEX,说明,整包
1,2603190102400001,示例第1行,FF55AA10F432363033313930313032343030303031,固定头+SN的ASCII,FF55AA10F432363033313930313032343030303031
2,2603190102400002,示例第2行,FF55AA10F432363033313930313032343030303032,固定头+SN的ASCII,FF55AA10F432363033313930313032343030303032
3,2603190102400003,示例第3行,FF55AA10F432363033313930313032343030303033,固定头+SN的ASCII,FF55AA10F432363033313930313032343030303033
4,2603190102400004,示例第4行,FF55AA10F432363033313930313032343030303034,固定头+SN的ASCII,FF55AA10F432363033313930313032343030303034
5,2603190102400005,示例第5行,FF55AA10F432363033313930313032343030303035,固定头+SN的ASCII,FF55AA10F432363033313930313032343030303035
6,2603190102400006,示例第6行,FF55AA10F432363033313930313032343030303036,固定头+SN的ASCII,FF55AA10F432363033313930313032343030303036
''';

/// 表格里的一行，按当前模式算出来的「这一行该怎么发」。
class BurnRowView {
  BurnRowView({
    required this.index,
    required this.code,
    required this.payloadHex,
    required this.valid,
    this.reason = '',
  });

  /// 0 基行号。
  final int index;

  /// 这一行「给人看的码」（列表显示 + 判重键）。
  final String code;

  /// 实际要发下去的整包（hex，无空格）。
  final String payloadHex;

  /// 能不能烧（缺列 / hex 不合法都算不能）。
  final bool valid;

  /// 不能烧的原因。
  final String reason;
}

/// ═══════════════════════════════════════════════════════════════════
/// 表格仓库 —— **每个系列各存一份表格**，列配置来自各自规格。
///
/// 解析时**整行都留着**，所以现场改「码在第几列 / 整包在第几列」
/// 不用重新导入文件，改完立刻按新列取数。
///
/// 存 `<应用文档目录>/SNBURN/table_<系列>.csv`（导入会复制一份，
/// 免得原文件被移走后打不开）。
/// ═══════════════════════════════════════════════════════════════════
class BurnTable extends ChangeNotifier {
  BurnTable._();

  static final BurnTable instance = BurnTable._();

  /// 全部数据行（不含表头），每行是拆分好的单元格。
  List<List<String>> _cells = <List<String>>[];

  String _name = '示例表格';
  String? _error;
  String _loadedFor = '';

  List<List<String>> get cells => _cells;
  String get name => _name;
  String? get error => _error;
  int get rowCount => _cells.length;

  Future<void>? _loading;

  /// 首次读表格：先激活系列配置，再决定读哪份。
  Future<void> loadIfNeeded(String seriesId, SeriesSpec spec) {
    if (_loadedFor == seriesId) return Future<void>.value();
    return _loading ??= _load(seriesId, spec);
  }

  Future<void> _load(String seriesId, SeriesSpec spec) async {
    final cfg = BurnConfig.instance;
    await cfg.activate(seriesId, spec);
    _loadedFor = seriesId;
    if (cfg.tablePath.isNotEmpty) {
      final file = File(cfg.tablePath);
      if (await file.exists()) {
        try {
          final bytes = await file.readAsBytes();
          final rows = parseCsv(_decode(bytes));
          if (rows.isNotEmpty) {
            _cells = rows;
            _name = cfg.tableName.isEmpty ? '已导入表格' : cfg.tableName;
            _error = null;
            notifyListeners();
            return;
          }
        } catch (e) {
          _error = '上次的表格读取失败：$e';
        }
      }
    }
    useSample(notify: false);
    notifyListeners();
  }

  /// 恢复内置示例表格。
  void useSample({bool notify = true}) {
    _cells = parseCsv(kSampleTableCsv);
    _name = '示例表格';
    _error = null;
    if (notify) notifyListeners();
    BurnConfig.instance.update((c) {
      c.tablePath = '';
      c.tableName = _name;
    });
  }

  /// 弹系统文件选择器导入 CSV。
  ///
  /// 返回 true = 导入成功；false = 用户取消；抛异常由上层弹窗。
  Future<bool> importFile() async {
    final picked = await FilePicker.platform.pickFiles(
      withData: true,
      type: FileType.any,
    );
    if (picked == null || picked.files.isEmpty) return false;
    final f = picked.files.single;
    Uint8List? bytes = f.bytes;
    if (bytes == null && f.path != null) {
      bytes = await File(f.path!).readAsBytes();
    }
    if (bytes == null) throw Exception('读不到文件内容');

    final text = _decode(bytes);
    final rows = parseCsv(text);
    if (rows.isEmpty) throw Exception('表格里没有数据行（第一行按表头跳过）');

    _cells = rows;
    _name = f.name;
    _error = null;

    // 复制一份到应用目录，避免原文件被移动/删除后打不开
    try {
      final cfg = BurnConfig.instance;
      final base = await _dataDir();
      final copy = File('${base.path}${Platform.pathSeparator}${cfg.tableFileName}');
      await copy.writeAsBytes(bytes);
      await cfg.update((c) {
        c.tablePath = copy.path;
        c.tableName = _name;
      });
    } catch (_) {
      // 复制失败也能用本次内存里的数据，不阻断
    }

    notifyListeners();
    return true;
  }

  /// 按当前列配置，取第 [index] 行（0 基）。
  ///
  /// [mode] 决定看哪一列、要不要自己拼包。
  BurnRowView? rowView(int index, BurnMode mode) {
    if (index < 0 || index >= _cells.length) return null;
    final cfg = BurnConfig.instance;
    final row = _cells[index];

    String cell(int col) =>
        (col >= 0 && col < row.length) ? row[col].trim() : '';

    if (mode.sendsRawPayload || mode == BurnMode.lookup) {
      final payloadHex = BurnProtocol.cleanHex(cell(cfg.hexCol));
      // 显示的码优先取「显示列」，显示列空就用整包列，至少能认出行
      var code = cell(cfg.displayCol);
      if (code.isEmpty) code = payloadHex;
      if (payloadHex.isEmpty) {
        return BurnRowView(
          index: index,
          code: code,
          payloadHex: '',
          valid: false,
          reason: '${cfg.hexColLetter} 列是空的',
        );
      }
      if (!BurnProtocol.isHex(payloadHex)) {
        return BurnRowView(
          index: index,
          code: code,
          payloadHex: '',
          valid: false,
          reason: '${cfg.hexColLetter} 列不是合法十六进制',
        );
      }
      return BurnRowView(
        index: index,
        code: code,
        payloadHex: payloadHex,
        valid: true,
      );
    }

    // single 用不到表格；tableSn 看 SM 码列，自己拼包
    final raw = cell(cfg.snCol);
    if (raw.isEmpty) {
      return BurnRowView(
        index: index,
        code: '',
        payloadHex: '',
        valid: false,
        reason: '${cfg.snColLetter} 列是空的',
      );
    }
    final payload = BurnProtocol.bytesToHex(
      BurnProtocol.buildSnPayload(cfg.headerHex, raw),
    );
    return BurnRowView(
      index: index,
      code: raw,
      payloadHex: payload,
      valid: true,
    );
  }

  /// 含关键字的行号（在「显示列」上做子串匹配，忽略大小写）。
  List<int> findRows(String keyword, BurnMode mode) {
    final key = keyword.trim().toUpperCase();
    if (key.isEmpty) return const <int>[];
    final out = <int>[];
    for (var i = 0; i < _cells.length; i++) {
      final view = rowView(i, mode);
      if (view == null) continue;
      if (view.code.toUpperCase().contains(key)) out.add(i);
    }
    return out;
  }

  // ── CSV ──────────────────────────────────────────────────────

  /// 解析 CSV：首行当表头跳过，空行跳过，单元格去首尾空格。
  ///
  /// 只按逗号切（和生产表格一致，不支持引号内逗号）。
  static List<List<String>> parseCsv(String text) {
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final out = <List<String>>[];
    var first = true;
    for (var line in lines) {
      if (first) {
        first = false;
        if (line.startsWith('\uFEFF')) line = line.substring(1);
        continue; // 表头
      }
      if (line.trim().isEmpty) continue;
      out.add(line.split(',').map((e) => e.trim()).toList());
    }
    return out;
  }

  /// 先按 UTF-8 严格解，失败再用宽松模式。
  ///
  /// 现场表格可能是 GBK —— 中文表头会变乱码，但 B/D/F 列的数据是 ASCII，
  /// 取列不受影响，所以不做编码转换。
  static String _decode(Uint8List bytes) {
    try {
      return const Utf8Decoder(allowMalformed: false).convert(bytes);
    } catch (_) {
      return const Utf8Decoder(allowMalformed: true).convert(bytes);
    }
  }

  static Future<Directory> _dataDir() async {
    final path = await BurnConfig.instance.dataDirPath();
    final dir = Directory(path);
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }
}
