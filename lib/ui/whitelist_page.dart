import 'dart:convert';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/code_list_store.dart';
import '../util/sn_excel.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 白名单配置页
///
/// 布局（自上而下）：
///   1. 导入 Excel（.xlsx）   + SM 码所在列下拉框（A~Z）
///   2. 导入 CSV              + SM 码所在列下拉框（A~Z）
///   3. 导入 TXT 文本（一行一个）
///   4. 搜索框 + 「搜索 / 下一个」（包含匹配，大小写不敏感）
///   中间大区域：白名单 SM 码列表（一行一个，**懒加载**，10 万条不卡顿；
///              长按某一行 → 复制 / 删除）
///   底部：确定 / 取消
///
/// 编码说明（导入时以弹窗通知告知用户）：
///   - 自动识别：UTF-8（含带 BOM）→ 直接读；
///             不是 UTF-8 → 按 GBK（Windows 中文默认「ANSI」）读；
///   - 读出乱码（出现 �）会明确提示，请用户把文件另存为 UTF-8 再导。
///
/// 「确定」条件：名单非空。空名单会把所有 SM 码全部拦下，属于乱配置，
/// 不允许确定。「取消」/系统返回 → 放弃本次修改。
/// ═══════════════════════════════════════════════════════════════════
class WhitelistPage extends StatefulWidget {
  const WhitelistPage({super.key, required this.store});

  final CodeListStore store;

  @override
  State<WhitelistPage> createState() => _WhitelistPageState();
}

class _WhitelistPageState extends State<WhitelistPage> {
  /// 编辑中的工作副本（确定时才写回 store）。
  late List<String> _codes;

  final ScrollController _scroll = ScrollController();
  final TextEditingController _searchCtl = TextEditingController();

  static const double _rowExtent = 46;

  /// 当前搜索的全部命中行号（0 起）+ 正在看的第几处。
  List<int> _matches = <int>[];
  int _matchPos = 0;

  // 列下拉框：A~Z（Excel / CSV 各自记住自己的选择）
  int _excelCol = 0;
  int _csvCol = 0;

  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _codes = List<String>.of(widget.store.whitelistCodes);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _searchCtl.dispose();
    super.dispose();
  }

  // -------------------- 导入 --------------------

  Future<void> _pickAndImport({required String ext}) async {
    if (_importing) return;
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: [ext],
      withData: true,
    );
    final file = res?.files.single;
    if (file == null || file.bytes == null) return; // 用户取消

    setState(() => _importing = true);
    try {
      final bytes = file.bytes!;
      List<String> imported;
      String encNote = '';

      if (ext == 'xlsx') {
        // xlsx 内部是 UTF-8 的 XML，无编码问题；10 万行可能要几秒，
        // 放 isolate 解析，不卡界面。
        imported = await compute(_parseXlsxColumn,
            (bytes: bytes, col: _excelCol));
        encNote = 'Excel 内部为 UTF-8，无编码问题';
      } else {
        final (text, enc, garbled) = _decodeAuto(bytes);
        imported = ext == 'csv'
            ? _parseCsvColumn(text, _csvCol)
            : _parseTxtLines(text);
        encNote = garbled
            ? '⚠️ 按 $enc 读取后发现乱码字符，请把文件另存为 UTF-8 后重新导入'
            : '已按 $enc 读取';
      }

      imported = CodeListStore.normalizeLines(imported);

      if (!mounted) return;
      if (imported.isEmpty) {
        // 乱配置防护：导入 0 条（列选错/文件是空的）→ 不动现有名单，
        // 明确提示，且底部「确定」依旧可用（保留旧数据）或禁用（本来就空）。
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: Theme.of(context).colorScheme.error,
          content: Text('没有从文件里读到任何内容（$encNote）。'
              '请确认 SM 码所在的列选对了、文件里有数据。'),
          duration: const Duration(seconds: 4),
        ));
        return;
      }

      // 导入成功：替换工作副本（同名去重已在 normalizeLines 内完成）
      setState(() {
        _codes = imported;
        _clearSearch();
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text('$encNote，本次导入 ${imported.length} 条'
            '（重复合并后）。可在下方长按删除，再点「确定」保存。'),
        duration: const Duration(seconds: 4),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Theme.of(context).colorScheme.error,
        content: Text('导入失败: $e'),
        duration: const Duration(seconds: 4),
      ));
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// isolate 入口：解析 xlsx 指定列。
  static List<String> _parseXlsxColumn(({Uint8List bytes, int col}) args) =>
      SnExcel.parseColumn(args.bytes, args.col);

  /// 编码自动识别：UTF-8（含 BOM）→ GBK 兜底。
  /// 返回（文本, 编码说明, 是否发现乱码字符）。
  static (String, String, bool) _decodeAuto(Uint8List bytes) {
    // 带 BOM 的 UTF-8
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return (utf8.decode(bytes.sublist(3)), 'UTF-8（带 BOM）', false);
    }
    // 严格 UTF-8 尝试（utf8.decode 默认不允许非法序列，会抛 FormatException）
    try {
      return (utf8.decode(bytes), 'UTF-8', false);
    } on FormatException {
      // 中文 Windows 记事本/Excel 另存的「ANSI」就是 GBK
      final text = const GbkCodec(allowMalformed: true).decode(bytes);
      final garbled = text.contains('\uFFFD');
      return (text, 'GBK/ANSI（Windows 中文默认）', garbled);
    }
  }

  /// CSV 指定列解析（带引号字段、引号内逗号/转义都能处理）。
  static List<String> _parseCsvColumn(String text, int col) {
    final out = <String>[];
    // 逐行解析；10 万行 × 简单状态机，毫秒级
    for (final line in const LineSplitter().convert(text)) {
      if (line.trim().isEmpty) continue;
      final cells = _splitCsvLine(line);
      if (col < cells.length) {
        out.add(cells[col]);
      }
    }
    return out;
  }

  /// 单行 CSV 拆分（处理引号包裹与 "" 转义）。
  static List<String> _splitCsvLine(String line) {
    final cells = <String>[];
    final buf = StringBuffer();
    var inQuote = false;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (inQuote) {
        if (c == '"') {
          if (i + 1 < line.length && line[i + 1] == '"') {
            buf.write('"');
            i++; // 跳过转义的第二个引号
          } else {
            inQuote = false;
          }
        } else {
          buf.write(c);
        }
      } else {
        if (c == '"') {
          inQuote = true;
        } else if (c == ',') {
          cells.add(buf.toString());
          buf.clear();
        } else {
          buf.write(c);
        }
      }
    }
    cells.add(buf.toString());
    return cells;
  }

  /// TXT 解析：一行一个；行内出现逗号/分号/制表符时再拆（容错）。
  static List<String> _parseTxtLines(String text) {
    final out = <String>[];
    for (final line in const LineSplitter().convert(text)) {
      final t = line.trim();
      if (t.isEmpty) continue;
      if (t.contains(',') || t.contains(';') || t.contains('\t')) {
        out.addAll(t.split(RegExp(r'[,;\t]')));
      } else {
        out.add(t);
      }
    }
    return out;
  }

  // -------------------- 搜索 --------------------

  void _clearSearch() {
    _matches = <int>[];
    _matchPos = 0;
    _searchQueryCache = null;
    _searchCtl.clear();
  }

  void _runSearch({required bool next}) {
    final q = _searchCtl.text.trim().toLowerCase();
    if (q.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text('先在搜索框里输入要找的内容（部分匹配即可）'),
        duration: Duration(seconds: 2),
      ));
      return;
    }
    // 换了关键词才重新计算命中（10 万条 contains 扫描 < 100ms）；
    // 关键词没变且上一轮就没找到 → 直接安静返回（已经提示过了）。
    if (_searchQueryCache != q) {
      _matches = <int>[
        for (var i = 0; i < _codes.length; i++)
          if (_codes[i].toLowerCase().contains(q)) i,
      ];
      _searchQueryCache = q;
      _matchPos = 0;
      if (_matches.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('没有找到包含「${_searchCtl.text.trim()}」的 SM 码'),
          duration: const Duration(seconds: 2),
        ));
        return;
      }
    } else if (_matches.isEmpty) {
      return;
    }
    if (next) {
      _matchPos = (_matchPos + 1) % _matches.length;
    }
    _jumpTo(_matches[_matchPos]);
    setState(() {});
  }

  String? _searchQueryCache;

  void _jumpTo(int index) {
    if (!_scroll.hasClients) return;
    final target = (index * _rowExtent)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  // -------------------- 长按操作 --------------------

  Future<void> _showRowActions(int index) async {
    final code = _codes[index];
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy),
              title: Text('复制 $code'),
              onTap: () => Navigator.pop(ctx, 'copy'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline,
                  color: Theme.of(ctx).colorScheme.error),
              title: Text('从白名单删除 $code'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (action == null) return;
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: code));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('已复制 $code'),
          duration: const Duration(seconds: 1),
        ));
      }
    } else if (action == 'delete') {
      setState(() {
        _codes.removeAt(index);
        _searchQueryCache = null; // 命中行号已失效，强制重算
      });
    }
  }

  // -------------------- UI --------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final canConfirm = _codes.isNotEmpty;

    return PopScope(
      // 系统返回 = 取消（不保存），与「取消」按钮同口径
      canPop: true,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('白名单配置'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Text(
                  '共 ${_codes.length} 条',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(color: cs.primary, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
        body: _importing
            ? const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('正在解析文件…\n（几万行的表格需要几秒钟）',
                        textAlign: TextAlign.center),
                  ],
                ),
              )
            : Column(
                children: [
                  // ---- 导入区 ----
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Column(
                      children: [
                        _ImportRow(
                          icon: Icons.table_chart,
                          label: '导入 Excel 表格（.xlsx）',
                          colValue: _excelCol,
                          onColChanged: (v) => setState(() => _excelCol = v),
                          onPick: () => _pickAndImport(ext: 'xlsx'),
                        ),
                        const SizedBox(height: 8),
                        _ImportRow(
                          icon: Icons.grid_on,
                          label: '导入 CSV 表格',
                          colValue: _csvCol,
                          onColChanged: (v) => setState(() => _csvCol = v),
                          onPick: () => _pickAndImport(ext: 'csv'),
                        ),
                        const SizedBox(height: 8),
                        _ImportRow(
                          icon: Icons.description,
                          label: '导入 TXT 文本（一行一个）',
                          onPick: () => _pickAndImport(ext: 'txt'),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 20),

                  // ---- 搜索区 ----
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _searchCtl,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '搜索（包含即可，如 8691）',
                              prefixIcon: const Icon(Icons.search, size: 20),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            onSubmitted: (_) => _runSearch(next: false),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => _runSearch(next: false),
                          child: const Text('搜索'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => _runSearch(next: true),
                          child: const Text('下一个'),
                        ),
                        if (_matches.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Text(
                              '${_matchPos + 1}/${_matches.length}',
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: cs.primary),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),

                  // ---- 名单列表（懒加载）----
                  Expanded(
                    child: _codes.isEmpty
                        ? Center(
                            child: Text(
                              '白名单是空的。\n'
                              '请先导入 Excel / CSV / TXT，或长按删除后确认。\n\n'
                              '空名单会把所有 SM 码全部拦截，\n'
                              '所以名单为空时不能点「确定」。',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: cs.onSurfaceVariant, height: 1.6),
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            itemCount: _codes.length,
                            itemExtent: _rowExtent, // 固定行高：滚动定位精确
                            itemBuilder: (context, index) {
                              final isMatch =
                                  _matches.isNotEmpty &&
                                      index == _matches[_matchPos];
                              return InkWell(
                                onLongPress: () => _showRowActions(index),
                                child: Container(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 16),
                                  decoration: BoxDecoration(
                                    color: isMatch
                                        ? cs.primaryContainer.withValues(alpha: 0.5)
                                        : null,
                                    border: Border(
                                      bottom: BorderSide(
                                          color: cs.outlineVariant, width: 0.5),
                                    ),
                                  ),
                                  alignment: Alignment.centerLeft,
                                  child: Row(
                                    children: [
                                      Text(
                                        '${index + 1}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: cs.outline,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures()
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          _codes[index],
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                      Icon(Icons.touch_app,
                                          size: 14, color: cs.outline),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),

                  // ---- 底部按钮 ----
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(false),
                              child: const Text('取消'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: canConfirm
                                  ? () {
                                      widget.store.setWhitelist(_codes);
                                      Navigator.of(context).pop(true);
                                    }
                                  : null, // 空名单 = 乱配置，不允许确定
                              icon: const Icon(Icons.check, size: 18),
                              label: Text(canConfirm
                                  ? '确定（${_codes.length} 条）'
                                  : '确定（名单为空，不可用）'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// 导入行：按钮 + （可选）列下拉框。
class _ImportRow extends StatelessWidget {
  const _ImportRow({
    required this.icon,
    required this.label,
    required this.onPick,
    this.colValue,
    this.onColChanged,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPick;
  final int? colValue;
  final ValueChanged<int>? onColChanged;

  static const _letters = [
    'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M',
    'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: onPick,
            icon: Icon(icon, size: 18),
            label: Text(label, overflow: TextOverflow.ellipsis),
          ),
        ),
        if (colValue != null && onColChanged != null) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('SM码列', style: theme.textTheme.bodySmall),
                const SizedBox(width: 4),
                DropdownButton<int>(
                  value: colValue,
                  underline: const SizedBox.shrink(),
                  isDense: true,
                  items: [
                    for (var i = 0; i < _letters.length; i++)
                      DropdownMenuItem<int>(
                        value: i,
                        child: Text(_letters[i]),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) onColChanged!(v);
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
