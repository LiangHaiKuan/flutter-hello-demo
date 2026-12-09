import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../burn/burn_log.dart';

/// 烧录日志页：把最近每次烧录的「发了什么 / 收到什么 / 判定成什么」摊开看。
///
/// 现场碰到「App 说成功、设备没反应」这种偶发问题，直接把这里的文本复制出来，
/// 一眼就能定位是没回包、回了别的、还是发出去的包本身就不对。
class BurnLogPage extends StatefulWidget {
  const BurnLogPage({super.key});

  @override
  State<BurnLogPage> createState() => _BurnLogPageState();
}

class _BurnLogPageState extends State<BurnLogPage> {
  String _text = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await BurnLog.read();
    if (!mounted) return;
    setState(() {
      _text = t;
      _loading = false;
    });
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('日志已复制')));
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空烧录日志？'),
        content: const Text('只删日志，不动烧录记录和表格。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await BurnLog.clear();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('烧录日志'),
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            tooltip: '复制全部',
            onPressed: _text.isEmpty ? null : _copy,
            icon: const Icon(Icons.copy_all),
          ),
          IconButton(
            tooltip: '清空',
            onPressed: _text.isEmpty ? null : _clear,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: cs.outlineVariant),
        ),
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _text.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(
                        '还没有烧录记录。\n烧一台之后这里会留下「发送 / 收到 / 判定」。',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.outline, height: 1.6),
                      ),
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                    child: SelectableText(
                      _text,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        height: 1.5,
                      ),
                    ),
                  ),
      ),
    );
  }
}
