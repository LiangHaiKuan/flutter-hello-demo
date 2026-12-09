import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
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
/// 支持两种源文件：
///   - `.csv` / `.txt`：按逗号切（与生产表格一致）；
///   - `.xlsx`：直接解压读表格（数字按原始文本取，不会被转成科学计数法，
///     SN 长数字不会丢精度；空单元格按列字母补齐，列不会错位）。
///
/// 解析时**整行都留着**，所以现场改「码在第几列 / 整包在第几列」
/// 不用重新导入文件，改完立刻按新列取数。
///
/// 存 `<应用文档目录>/SNBURN/table_<系列>.<原扩展名>`（导入会复制一份，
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

  /// 正在加载的系列（同一系列并发调用只跑一次）。
  String _busyFor = '';
  Future<void>? _busy;

  /// 首次读表格：先激活系列配置，再决定读哪份。
  ///
  /// **每次都要按系列重读**：以前这里把「第一次加载」的 future 永久缓存了，
  /// 结果先开自营再进 T11，T11 拿到的还是自营那张表 —— 按 T11 的列号去取
  /// 自营表的列，发出去就是一包垃圾数据（设备毫无反应，还被判定成成功）。
  Future<void> loadIfNeeded(String seriesId, SeriesSpec spec) {
    if (_loadedFor == seriesId && _busy == null) return Future<void>.value();
    if (_busy != null && _busyFor == seriesId) return _busy!;
    _busyFor = seriesId;
    final task = _load(seriesId, spec);
    _busy = task;
    task.whenComplete(() {
      if (identical(_busy, task)) {
        _busy = null;
        _busyFor = '';
      }
    });
    return task;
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
          final rows = _parseBytes(bytes, cfg.tablePath);
          if (rows.isNotEmpty) {
            _cells = rows;
            _name = cfg.tableName.isEmpty ? '已导入表格' : cfg.tableName;
            _error = null;
            notifyListeners();
            return;
          }
          _error = '上次导入的表格解析不出数据行';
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

  /// 弹系统文件选择器导入表格（.xlsx / .csv / .txt）。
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
    if (_isOldXls(bytes, f.name)) {
      throw Exception('这是旧版 .xls 格式（加密的二进制表格），解析不了。\n'
          '请在 Excel / WPS 里「另存为」.xlsx 或 .csv 再导入。');
    }

    final rows = _parseBytes(bytes, f.name);
    if (rows.isEmpty) {
      throw Exception('这个文件里没有数据行。\n'
          '（表格第一行当表头跳过，第二行开始才算数据）');
    }

    _cells = rows;
    _name = f.name;
    _error = null;

    // 复制一份到应用目录，避免原文件被移动/删除后打不开
    try {
      final cfg = BurnConfig.instance;
      final base = await _dataDir();
      final ext = _extOf(f.name);
      final copy = File(
          '${base.path}${Platform.pathSeparator}${cfg.tableFileNameFor(ext)}');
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

  /// 各列「有数据的行数」（下标 = 0 基列号），给现场核对列号用。
  ///
  /// 例：返回 [1054, 1054, 0, 980] 表示 A 列 1054 行有值、C 列全空。
  List<int> columnFillCount({int maxCols = 12}) {
    final counts = List<int>.filled(maxCols, 0);
    for (final row in _cells) {
      for (var i = 0; i < maxCols && i < row.length; i++) {
        if (row[i].trim().isNotEmpty) counts[i]++;
      }
    }
    return counts;
  }

  /// 某一列有数据的行数（超范围返回 0）。
  int fillCountOf(int col) {
    if (col < 0) return 0;
    var n = 0;
    for (final row in _cells) {
      if (col < row.length && row[col].trim().isNotEmpty) n++;
    }
    return n;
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
      // 报文体检：导错表格 / 列号指偏时，这一列取出来的根本不是本系列报文。
      // 发下去设备只会毫无反应，现场还以为「有时候烧不了」—— 当场拦下来更好。
      final problem = BurnProtocol.payloadProblem(
        payloadHex,
        prefix: cfg.spec.payloadPrefix,
        minBytes: cfg.spec.minPayloadBytes,
      );
      if (problem != null) {
        return BurnRowView(
          index: index,
          code: code,
          payloadHex: payloadHex,
          valid: false,
          reason: problem,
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

  /// 精确匹配某个码所在的行（找不到 -1）。续烧定位用。
  int indexOfCode(String code, BurnMode mode) {
    final key = BurnProtocol.normalizeCode(code);
    if (key.isEmpty) return -1;
    for (var i = 0; i < _cells.length; i++) {
      final view = rowView(i, mode);
      if (view == null || !view.valid) continue;
      if (BurnProtocol.normalizeCode(view.code) == key) return i;
    }
    return -1;
  }

  /// 在多种烧录方式下找这个码（SN / HEX 共享进度用）。
  ///
  /// SN 模式看码列、HEX 模式看整包列，显示列可能不同，
  /// 所以换入口之后光按当前模式查可能找不到，这里挨个模式试一遍。
  int indexOfCodeAny(String code, List<BurnMode> modes) {
    for (final m in modes) {
      final idx = indexOfCode(code, m);
      if (idx >= 0) return idx;
    }
    return -1;
  }

  // ── 解析入口 ──────────────────────────────────────────────────

  /// 按文件内容（不是扩展名）判断格式，返回数据行。
  ///
  /// xlsx 是 zip，头两字节固定 `PK`；其余按文本 CSV 处理。
  static List<List<String>> _parseBytes(Uint8List bytes, String name) {
    if (bytes.length >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
      return parseXlsx(bytes);
    }
    return parseCsv(_decode(bytes));
  }

  static bool _isOldXls(Uint8List bytes, String name) {
    final lower = name.toLowerCase();
    if (!lower.endsWith('.xls')) return false;
    // 旧版 .xls 是 OLE 复合文档，头 8 字节 D0 CF 11 E0
    return bytes.length > 8 &&
        bytes[0] == 0xD0 &&
        bytes[1] == 0xCF &&
        bytes[2] == 0x11 &&
        bytes[3] == 0xE0;
  }

  static String _extOf(String fileName) {
    final i = fileName.lastIndexOf('.');
    if (i < 0 || i == fileName.length - 1) return '.csv';
    final ext = fileName.substring(i).toLowerCase();
    if (ext == '.xlsx' || ext == '.csv' || ext == '.txt') return ext;
    return '.csv';
  }

  // ── CSV ──────────────────────────────────────────────────────

  /// 解析 CSV：空行跳过，单元格去首尾空格。
  ///
  /// 只按逗号切（和生产表格一致，不支持引号内逗号）。
  /// 表头/大标题由 [_dropLeadingHeaderRows] 统一判断（和 xlsx 一套规则），
  /// 所以「没有表头、第一行就是数据」的表格也不会被误吃一行。
  static List<List<String>> parseCsv(String text) {
    final lines =
        text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final out = <List<String>>[];
    var first = true;
    for (var line in lines) {
      if (first) {
        first = false;
        if (line.startsWith('\uFEFF')) line = line.substring(1);
      }
      if (line.trim().isEmpty) continue;
      out.add(line.split(',').map((e) => e.trim()).toList());
    }
    return _dropLeadingHeaderRows(out);
  }

  // ── XLSX ─────────────────────────────────────────────────────

  /// 解析 .xlsx（zip + xml），取第一个工作表。
  ///
  /// 数字单元格直接取 xml 原文（不会变成 `2.6E+15`），
  /// 空单元格按 `r="B2"` 里的列字母补位，所以列永远不会错位。
  static List<List<String>> parseXlsx(Uint8List bytes) {
    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      throw Exception('这个 .xlsx 解不开（文件可能损坏或加密了）：$e');
    }

    // 1) 共享字符串表
    final shared = <String>[];
    final sst = _entryText(archive, 'xl/sharedStrings.xml');
    if (sst != null) {
      for (final si in RegExp(r'<si[\s\S]*?</si>').allMatches(sst)) {
        shared.add(_textOf(si.group(0)!));
      }
    }

    // 2) 第一个工作表（优先 workbook.xml 里排第一的那个）
    final sheet = _firstSheetXml(archive);
    if (sheet == null) throw Exception('.xlsx 里找不到工作表');

    final rows = <List<String>>[];
    for (final row in RegExp(r'<row[^>]*>([\s\S]*?)</row>').allMatches(sheet)) {
      final body = row.group(1) ?? '';
      final cells = <int, String>{};
      var maxCol = -1;
      for (final c in RegExp(r'<c([^>]*?)(?:/>|>([\s\S]*?)</c>)').allMatches(body)) {
        final attrs = c.group(1) ?? '';
        final inner = c.group(2) ?? '';
        final ref = RegExp(r'r="([A-Z]+)\d+"').firstMatch(attrs)?.group(1);
        final col = ref == null ? cells.length : _colIndex(ref);
        final type = RegExp(r't="([^"]+)"').firstMatch(attrs)?.group(1);
        final text = _cellText(type, inner, shared);
        cells[col] = text;
        if (col > maxCol) maxCol = col;
      }
      if (maxCol < 0) {
        rows.add(<String>[]);
        continue;
      }
      final list = List<String>.filled(maxCol + 1, '');
      cells.forEach((col, v) {
        if (col >= 0 && col < list.length) list[col] = v;
      });
      rows.add(list);
    }

    // 去掉整行全空
    final cleaned = rows.where((r) => r.any((e) => e.trim().isNotEmpty)).toList();
    return _dropLeadingHeaderRows(cleaned);
  }

  static String _cellText(String? type, String inner, List<String> shared) {
    final v = RegExp(r'<v>([\s\S]*?)</v>').firstMatch(inner)?.group(1);
    switch (type) {
      case 's': // 共享字符串
        final idx = int.tryParse((v ?? '').trim());
        if (idx != null && idx >= 0 && idx < shared.length) return shared[idx];
        return '';
      case 'inlineStr':
      case 'str':
        return _textOf(inner);
      case 'b':
        return (v ?? '').trim() == '1' ? 'TRUE' : 'FALSE';
      case 'e':
        return '';
      default:
        // 数字 / 日期：**保留原文**，避免大整数被转成科学计数法
        return (v ?? '').replaceAll('&lt;', '<').replaceAll('&gt;', '>')
            .replaceAll('&amp;', '&').trim();
    }
  }

  /// `<si>` / `<is>` 里的可见文本（多个 `<t>` 拼起来，忽略拼音注释）。
  static String _textOf(String xml) {
    final clean = xml.replaceAll(RegExp(r'<rPh[\s\S]*?</rPh>'), '');
    final buf = StringBuffer();
    for (final t in RegExp(r'<t[^>]*>([\s\S]*?)</t>').allMatches(clean)) {
      buf.write(t.group(1));
    }
    var s = buf.toString();
    if (s.isEmpty) {
      final m = RegExp(r'<t[^>]*/>').hasMatch(clean);
      if (m) return '';
    }
    s = s
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
    return s.trim();
  }

  /// 列字母 → 0 基下标（`B` → 1，`AA` → 26）。
  static int _colIndex(String letters) {
    var idx = 0;
    for (var i = 0; i < letters.length; i++) {
      idx = idx * 26 + (letters.codeUnitAt(i) - 64);
    }
    return idx - 1;
  }

  /// 找到第一个工作表的 xml 文本。
  static String? _firstSheetXml(Archive archive) {
    // workbook.xml → <sheet name="..." sheetId="1" r:id="rId1"/>
    // rels 文件 → rId1 对应 worksheets/sheet1.xml
    var target = 'xl/worksheets/sheet1.xml';
    final wb = _entryText(archive, 'xl/workbook.xml');
    final rels = _entryText(archive, 'xl/_rels/workbook.xml.rels');
    if (wb != null && rels != null) {
      final rid = RegExp(r'<sheet\b[^>]*r:id="([^"]+)"')
          .firstMatch(wb)
          ?.group(1);
      if (rid != null) {
        for (final rel
            in RegExp(r'<Relationship\b[^>]*/>').allMatches(rels)) {
          final tag = rel.group(0)!;
          if (!tag.contains('"$rid"')) continue;
          final path = RegExp(r'Target="([^"]+)"').firstMatch(tag)?.group(1);
          if (path == null) continue;
          target = path.startsWith('/') ? path.substring(1) : 'xl/$path';
          break;
        }
      }
    }
    final direct = _entryText(archive, target);
    if (direct != null) return direct;
    // 兜底：随便找一个 sheet xml
    for (final f in archive.files) {
      if (f.name.startsWith('xl/worksheets/') && f.name.endsWith('.xml')) {
        final t = _entryText(archive, f.name);
        if (t != null) return t;
      }
    }
    return null;
  }

  static String? _entryText(Archive archive, String name) {
    ArchiveFile? hit;
    for (final f in archive.files) {
      if (f.name == name) {
        hit = f;
        break;
      }
    }
    if (hit == null) return null;
    // archive 3.x：content 是 dynamic（解压后的 Uint8List）；
    // archive 4.x：content 是 Uint8List?。两种都按 List<int> 取，
    // 不用 readBytes()（3.x 里没有这个方法）。
    final content = hit.content;
    List<int>? bytes;
    if (content is List<int>) {
      bytes = content;
    } else if (content is String) {
      bytes = utf8.encode(content);
    }
    if (bytes == null) return null;
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// 丢掉开头「不像数据」的行（大标题 / 表头），最多 3 行。
  ///
  /// 生产线表格常见两种开头：
  ///   第 1 行 `A4+ SN号1100个生产文件`（只有一个格有字）
  ///   第 2 行 `设备ID | 设备序列号 | 测试架烧录 | 蓝牙烧录 …`
  /// 判定靠三条，任一条命中就算表头：
  ///   1. 整行只有一格有字（且不是长 hex）→ 大标题；
  ///   2. 一半以上的格含表头词（序号/SN/码/HEX/备注/设备/序列号/烧录…）；
  ///   3. 这一行有中文，而**下一行同样的列一个中文都没有** → 中文只在表头出现。
  /// 第 3 条是关键：数据行（SN / hex / 批号）基本不含中文，
  /// 所以「设备序列号」这种表头也能认出来，不会当成一个码去烧。
  static List<List<String>> _dropLeadingHeaderRows(List<List<String>> rows) {
    if (rows.isEmpty) return rows;

    var totalCells = 0;
    for (final r in rows) {
      totalCells += r.where((e) => e.trim().isNotEmpty).length;
    }
    final avgFilled = totalCells / rows.length;
    final allowSingleAsTitle = avgFilled >= 2.0;

    var start = 0;
    while (start < rows.length && start < 3) {
      final row = rows[start];
      final next = start + 1 < rows.length ? rows[start + 1] : null;
      if (!_isHeaderLike(row, next, allowSingleAsTitle)) break;
      start++;
    }
    return rows.sublist(start);
  }

  static const List<String> _headerKeywords = [
    '序号', 'sn', 'sn号', '码', 'hex', '报文', '备注', 'mac', '说明',
    '名称', '型号', '时间', '设备', '序列号', '烧录', '批号', '测试', '编码',
  ];

  static bool _isHeaderLike(
    List<String> row,
    List<String>? next,
    bool allowSingleAsTitle,
  ) {
    final filled = <int, String>{};
    for (var i = 0; i < row.length; i++) {
      final v = row[i].trim();
      if (v.isNotEmpty) filled[i] = v;
    }
    if (filled.isEmpty) return false;

    // 1) 大标题：整行只有一格有字，且那格不像数据（长 hex / 有逗号）
    if (filled.length == 1 && allowSingleAsTitle) {
      final only = filled.values.first.toLowerCase();
      final looksData =
          RegExp(r'^[0-9a-f]{6,}$').hasMatch(only) || only.contains(',');
      if (!looksData) return true;
    }

    // 2) 表头词过半
    final hits = filled.values
        .where((v) => _headerKeywords.any((k) => v.toLowerCase().contains(k)))
        .length;
    if (hits * 2 >= filled.length) return true;

    // 3) 某列「这一行是纯中文短语，下一行同一列不含中文」→ 表头
    //
    // 生产表头长这样：设备ID | 设备序列号 | 测试架烧录 | 蓝牙烧录 | 代理商 | 批号
    // 数据行里虽然也有中文（代理商「灵犀汇联」），但下一行同一列**仍然是中文**，
    // 所以只认「中文只出现在这一行」的列，不会被代理商列带偏。
    if (next == null) return false;
    for (final e in filled.entries) {
      if (!_isCjkOnly(e.value)) continue;
      final below = e.key < next.length ? next[e.key].trim() : '';
      if (!_hasChinese(below)) return true;
    }
    return false;
  }

  /// 整串是不是「纯中文短语」（允许空格和全角标点）。
  static bool _isCjkOnly(String s) {
    var hasCn = false;
    for (final r in s.trim().runes) {
      if (r >= 0x4E00 && r <= 0x9FFF) {
        hasCn = true;
        continue;
      }
      if (r == 0x20 || (r >= 0x3000 && r <= 0x303F) ||
          (r >= 0xFF00 && r <= 0xFF65)) {
        continue;
      }
      return false;
    }
    return hasCn;
  }

  static bool _hasChinese(String s) =>
      RegExp(r'[\u4e00-\u9fa5]').hasMatch(s);

  /// 先按 UTF-8 严格解，失败再用宽松模式。
  ///
  /// 现场表格可能是 GBK —— 中文表头会变乱码，但码列的数据是 ASCII，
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
