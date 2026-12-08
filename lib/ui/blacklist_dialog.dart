import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/code_list_store.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 黑名单编辑对话框
///
/// - 多行文本框，**一行一个 SM 码**；
/// - 长按可 复制 / 粘贴 / 全选（TextField 自带手柄，无需额外代码）；
/// - 「确定」保存（自动去空白、去重、丢空行）；「取消」不保存；
/// - 清空全部内容再确定 = 清空黑名单。
/// ═══════════════════════════════════════════════════════════════════
Future<void> showBlacklistEditor(BuildContext context, CodeListStore store) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _BlacklistDialog(store: store),
  );
}

class _BlacklistDialog extends StatefulWidget {
  const _BlacklistDialog({required this.store});

  final CodeListStore store;

  @override
  State<_BlacklistDialog> createState() => _BlacklistDialogState();
}

class _BlacklistDialogState extends State<_BlacklistDialog> {
  late final TextEditingController _ctl;

  @override
  void initState() {
    super.initState();
    // 每行一条还原；码量通常不大（黑名单是人工维护的少量条目），
    // 全量回填即可；超长时也只回填前 5000 行防卡顿。
    final lines = widget.store.blacklistCodes;
    _ctl = TextEditingController(
      text: lines.length > 5000
          ? lines.take(5000).join('\n')
          : lines.join('\n'),
    );
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  int get _lineCount => CodeListStore.normalizeLines(_ctl.text.split('\n')).length;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return AlertDialog(
      title: Row(children: [
        Icon(Icons.block, size: 22, color: cs.error),
        const SizedBox(width: 8),
        const Text('编辑黑名单'),
      ]),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '一行一个 SM 码；长按文本框可 复制 / 粘贴 / 全选。\n'
              '启用黑名单后，扫码输入里出现名单内的 SM 码将被拦截、不升级。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _ctl,
              minLines: 8,
              maxLines: 14,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              enableInteractiveSelection: true, // 长按选择/复制/粘贴/全选
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 14,
                height: 1.5,
              ),
              decoration: InputDecoration(
                hintText: '例如：\n8691234567890123\nA4X-2026-0001',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                contentPadding: const EdgeInsets.all(12),
              ),
              onChanged: (_) => setState(() {}), // 刷新底部计数
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.format_list_numbered, size: 14, color: cs.outline),
                const SizedBox(width: 4),
                Text(
                  '当前共 ${_lineCount} 条（去重后）',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () {
                    _ctl.clear();
                    setState(() {});
                  },
                  icon: const Icon(Icons.clear_all, size: 16),
                  label: const Text('清空'),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(), // 取消：不保存
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: () {
            widget.store.setBlacklist(_ctl.text.split('\n'));
            Navigator.of(context).pop();
          },
          icon: const Icon(Icons.check, size: 18),
          label: const Text('确定'),
        ),
      ],
    );
  }
}

/// 供外部（白名单页等）复制的剪贴板小工具。
Future<void> copyToClipboard(String text, {String? tip}) async {
  await Clipboard.setData(ClipboardData(text: text));
}
