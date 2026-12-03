import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 调整上限 / 二次确认等管理弹窗。
///
/// **为什么不用「现建一个 TextEditingController 再 dispose」的写法**：
/// `showDialog` 返回时弹窗还在播退场动画，输入框仍在引用这个 controller，
/// 这时候 dispose 会触发 framework 的
/// `'_dependents.isEmpty': is not true` 断言 → 整页红屏。
/// 所以输入框的 controller 必须由**弹窗自己的 State** 持有并释放。
/// ═══════════════════════════════════════════════════════════════════

/// 二次确认弹窗。返回 true 表示用户确认继续。
class ConfirmDialog extends StatelessWidget {
  const ConfirmDialog({super.key, required this.title, required this.content});

  final String title;
  final String content;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Row(children: [
        const Icon(Icons.tune, size: 22),
        const SizedBox(width: 8),
        Flexible(child: Text(title)),
      ]),
      content: Text(content, style: theme.textTheme.bodyMedium),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('确认'),
        ),
      ],
    );
  }
}

/// 设置设备数量上限弹窗。返回新上限值；取消返回 null。
class MaxCountDialog extends StatefulWidget {
  const MaxCountDialog({
    super.key,
    required this.currentMax,
    this.minAllowed = 1,
    this.minAllowedHint,
    this.maxAllowed = 200,
  });

  /// 当前上限（用于预填输入框）。
  final int currentMax;

  /// 允许的最小值（例如不能小于已勾选的台数）。
  final int minAllowed;

  /// 最小值不满足时的提示文案；为空用默认文案。
  final String? minAllowedHint;

  /// 允许的最大值。
  final int maxAllowed;

  @override
  State<MaxCountDialog> createState() => _MaxCountDialogState();
}

class _MaxCountDialogState extends State<MaxCountDialog> {
  late final TextEditingController _numCtl =
      TextEditingController(text: '${widget.currentMax}');
  String? _error;

  @override
  void dispose() {
    _numCtl.dispose();
    super.dispose();
  }

  void _apply() {
    final v = int.tryParse(_numCtl.text.trim());
    if (v == null || v < 1) {
      setState(() => _error = '请输入有效数字（≥1）');
      return;
    }
    if (v > widget.maxAllowed) {
      setState(() => _error = '最多 ${widget.maxAllowed} 台');
      return;
    }
    if (v < widget.minAllowed) {
      setState(() => _error = widget.minAllowedHint ?? '不能小于 ${widget.minAllowed}');
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('设置设备数量上限'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('当前上限：${widget.currentMax} 台',
              style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
          TextField(
            controller: _numCtl,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(
              labelText: '新的上限（≥1）',
              border: const OutlineInputBorder(),
              errorText: _error,
              helperText: '建议 5~20，太多会影响节拍',
              prefixIcon: const Icon(Icons.tune, size: 20),
            ),
            onSubmitted: (_) => _apply(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _apply, child: const Text('应用')),
      ],
    );
  }
}

/// 弹出「二次确认」。返回 true 表示确认继续。
///
/// 调用方须自行 `if (!mounted) return;` 检查。
Future<bool> showRcConfirm(
  BuildContext context, {
  required String title,
  required String content,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ConfirmDialog(title: title, content: content),
  );
  if (ok != true) return false;
  // 等弹窗退场动画走完，避免紧接着打开的下一个弹窗 autofocus 异常
  await Future<void>.delayed(const Duration(milliseconds: 250));
  return true;
}

/// 弹出新上限设置。返回新上限；取消返回 null。
Future<int?> showMaxCountDialog(
  BuildContext context, {
  required int currentMax,
  int minAllowed = 1,
  String? minAllowedHint,
  int maxAllowed = 200,
}) {
  return showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (_) => MaxCountDialog(
      currentMax: currentMax,
      minAllowed: minAllowed,
      minAllowedHint: minAllowedHint,
      maxAllowed: maxAllowed,
    ),
  );
}
