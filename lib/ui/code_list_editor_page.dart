import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/code_list_store.dart';

/// 名单编辑页（黑 / 白通用）：手动一行一个 + TXT 文件导入。
///
/// - 手动输入：多行文本框，一行一个码；
/// - TXT 导入：一行一个码，UTF-8 解码（SN 码为 ASCII，不受中文编码影响）；
/// - 确定：去空白、去重、丢空行后写回 store；清空后点确定 = 清空名单（会二次确认）。
///
/// 代码来源：main 分支 `lib/scan_input/src/code_list_editor.dart`，
/// 只改了 import 路径，逻辑保持一致。
class CodeListEditorPage extends StatefulWidget {
  const CodeListEditorPage({
    super.key,
    required this.kind,
    required this.store,
  });

  /// 'black' = 黑名单，'white' = 白名单。
  final String kind;
  final CodeListStore store;

  @override
  State<CodeListEditorPage> createState() => _CodeListEditorPageState();
}

class _CodeListEditorPageState extends State<CodeListEditorPage> {
  late final TextEditingController _ctl;
  bool _importing = false;

  bool get _isBlack => widget.kind == 'black';
  String get _title => _isBlack ? '编辑黑名单' : '编辑白名单';

  @override
  void initState() {
    super.initState();
    final lines =
        _isBlack ? widget.store.blacklistCodes : widget.store.whitelistCodes;
    _ctl = TextEditingController(text: lines.join('\n'));
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  int get _lineCount => CodeListStore.normalizeLines(_ctl.text.split('\n')).length;

  Future<void> _importTxt() async {
    if (_importing) return;
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['txt'],
      withData: true,
    );
    final file = res?.files.single;
    if (file == null || file.bytes == null) return;
    setState(() => _importing = true);
    try {
      final bytes = file.bytes!;
      String text;
      String encNote;
      if (bytes.length >= 3 &&
          bytes[0] == 0xEF &&
          bytes[1] == 0xBB &&
          bytes[2] == 0xBF) {
        text = utf8.decode(bytes.sublist(3), allowMalformed: true);
        encNote = 'UTF-8（带 BOM）';
      } else {
        try {
          text = utf8.decode(bytes);
          encNote = 'UTF-8';
        } on FormatException {
          // 非 UTF-8（如 Windows 中文 ANSI/GBK）。SN 码为 ASCII，
          // 用 latin1 逐字节解码即可完整保留码值；中文备注可能乱码，但不影响码。
          text = latin1.decode(bytes);
          encNote = '按字节读取（若含中文备注可能乱码，码本身不受影响）';
        }
      }
      final imported = CodeListStore.normalizeLines(text.split('\n'));
      if (imported.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('文件里没读到任何码（一行一个），请检查文件内容'),
          ));
        }
        return;
      }
      _ctl.text = imported.join('\n');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已按 $encNote 导入 ${imported.length} 条')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _save() async {
    final lines = CodeListStore.normalizeLines(_ctl.text.split('\n'));
    // 空名单允许保存（= 清空），但要确认一次，避免手滑清掉几万条
    if (lines.isEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认清空名单？'),
          content: Text(_isBlack
              ? '黑名单将被清空（0 条）。\n清空后黑名单不再拦截任何码。'
              : '白名单将被清空（0 条）。\n清空后若白名单仍启用，所有码都会被拦截。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('确认清空'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    if (_isBlack) {
      widget.store.setBlacklist(lines);
    } else {
      widget.store.setWhitelist(lines);
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(_title)),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '一行一个码；长按文本框可复制 / 粘贴 / 全选。\n'
              '${_isBlack ? "启用黑名单后，名单内的码会被拦截。" : "启用白名单后，不在名单内的码会被拦截。"}',
              style: TextStyle(color: cs.onSurfaceVariant, height: 1.45),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.upload_file, size: 18),
                  label: Text(_importing ? '导入中…' : '导入 TXT 文件'),
                  onPressed: _importing ? null : _importTxt,
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  icon: const Icon(Icons.clear_all, size: 16),
                  label: const Text('清空'),
                  onPressed: () {
                    _ctl.clear();
                    setState(() {});
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: TextField(
                controller: _ctl,
                maxLines: null,
                expands: true,
                keyboardType: TextInputType.multiline,
                textAlignVertical: TextAlignVertical.top,
                style: const TextStyle(
                    fontFamily: 'monospace', fontSize: 14, height: 1.5),
                decoration: InputDecoration(
                  hintText: '例如：\n8691234567890123\nA4X-2026-0001',
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                  contentPadding: const EdgeInsets.all(12),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(height: 8),
            Text('当前共 $_lineCount 条（去重后）',
                style: TextStyle(color: cs.onSurfaceVariant)),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  icon: const Icon(Icons.check, size: 18),
                  label: Text('确定（$_lineCount 条）'),
                  onPressed: _save,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
