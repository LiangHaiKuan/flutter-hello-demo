import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'code_list_editor.dart';
import 'code_list_store.dart';
import 'scan_input_store.dart';

/// 扫码配置页：扫描方式 / 数量过滤 / 码文本处理 / 黑白名单。
class ScanConfigPage extends StatefulWidget {
  const ScanConfigPage({
    super.key,
    required this.store,
    required this.codeLists,
  });

  final ScanInputStore store;
  final CodeListStore codeLists;

  @override
  State<ScanConfigPage> createState() => _ScanConfigPageState();
}

class _ScanConfigPageState extends State<ScanConfigPage> {
  ScanInputStore get s => widget.store;
  CodeListStore get l => widget.codeLists;

  // 一次性控制器：内容只在进页面时读一次，改动直接写回 store，
  // 不用 AnimatedBuilder 整页重建（避免输入框写回 → 广播 → 死循环白屏）。
  late final TextEditingController _countCtl =
      TextEditingController(text: s.scanCount == 0 ? '' : '${s.scanCount}');
  late final TextEditingController _prefixCtl =
      TextEditingController(text: s.prefixFilter);
  late final TextEditingController _addPrefixCtl =
      TextEditingController(text: s.addPrefixText);
  late final TextEditingController _addSuffixCtl =
      TextEditingController(text: s.addSuffixText);
  late final TextEditingController _delFrontCtl = TextEditingController(
      text: s.deleteFrontCount > 0 ? '${s.deleteFrontCount}' : '');
  late final TextEditingController _delBackCtl = TextEditingController(
      text: s.deleteBackCount > 0 ? '${s.deleteBackCount}' : '');

  @override
  void dispose() {
    _countCtl.dispose();
    _prefixCtl.dispose();
    _addPrefixCtl.dispose();
    _addSuffixCtl.dispose();
    _delFrontCtl.dispose();
    _delBackCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    Widget section(String title) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 4),
          child: Text(title,
              style: theme.textTheme.labelLarge?.copyWith(color: cs.primary)),
        );

    Widget row(String label, Widget control, {String? note}) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [Expanded(child: Text(label)), control]),
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(note,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant)),
              ),
          ],
        );

    return Scaffold(
      appBar: AppBar(title: const Text('扫码配置')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('改动立即生效并保存',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: cs.onSurfaceVariant)),

            section('扫描方式'),
            row(
              '自动扫描（连续扫描）',
              Switch(
                value: s.autoScan,
                onChanged: (v) => setState(() => s.autoScan = v),
              ),
              note: s.autoScan
                  ? '进入即持续识别，扫到一台后停 ${s.intervalMs} 毫秒继续下一台'
                  : '每按一次「扫一扫」主动识别一次',
            ),
            row(
              '连续扫描间隔',
              SizedBox(
                width: 120,
                child: DropdownButton<int>(
                  value: s.intervalMs,
                  isDense: true,
                  underline: const SizedBox.shrink(),
                  items: const [300, 600, 1000, 1500, 2000]
                      .map((v) => DropdownMenuItem(value: v, child: Text('$v 毫秒')))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => s.intervalMs = v);
                  },
                ),
              ),
            ),

            section('数量与过滤'),
            row(
              '扫码个数',
              SizedBox(
                width: 90,
                child: TextField(
                  controller: _countCtl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    hintText: '不限',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  ),
                  onChanged: (v) => s.scanCount = int.tryParse(v.trim()) ?? 0,
                ),
              ),
              note: s.scanCount == 1
                  ? '★ 填 1：扫到一个码就自动返回一行数据，不用点确定'
                  : '扫够个数后继续扫只震动提醒；留空 = 不限，点确定返回多行',
            ),
            row(
              '防止重复',
              Switch(
                value: s.preventDuplicate,
                onChanged: (v) => setState(() => s.preventDuplicate = v),
              ),
              note: '已扫过的码再出现只震动提醒，不重复加入',
            ),
            row(
              '过滤固定前缀才通过',
              SizedBox(
                width: 140,
                child: TextField(
                  controller: _prefixCtl,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    hintText: '不过滤',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  ),
                  onChanged: (v) => s.prefixFilter = v,
                ),
              ),
              note: '非空时：只接受以该前缀开头的码',
            ),

            section('码文本处理（默认全部不启用）'),
            row(
              '加前缀',
              _ToggleText(
                enabled: s.addPrefixEnabled,
                controller: _addPrefixCtl,
                onEnabled: (v) => setState(() => s.addPrefixEnabled = v),
                onText: (v) => s.addPrefixText = v,
                hint: '拼在码前面',
              ),
            ),
            row(
              '加后缀',
              _ToggleText(
                enabled: s.addSuffixEnabled,
                controller: _addSuffixCtl,
                onEnabled: (v) => setState(() => s.addSuffixEnabled = v),
                onText: (v) => s.addSuffixText = v,
                hint: '拼在码后面',
              ),
            ),
            row(
              '删除前面',
              _ToggleNum(
                enabled: s.deleteFrontEnabled,
                controller: _delFrontCtl,
                onEnabled: (v) => setState(() => s.deleteFrontEnabled = v),
                onCount: (v) => s.deleteFrontCount = v,
                unit: '个字符',
              ),
            ),
            row(
              '删除后面',
              _ToggleNum(
                enabled: s.deleteBackEnabled,
                controller: _delBackCtl,
                onEnabled: (v) => setState(() => s.deleteBackEnabled = v),
                onCount: (v) => s.deleteBackCount = v,
                unit: '个字符',
              ),
            ),

            section('黑白名单（扫码时拦截）'),
            row(
              '启用黑名单（名单内拦截）',
              Switch(
                value: l.blacklistEnabled,
                onChanged: (v) => setState(() => l.setBlacklistEnabled(v)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 2),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.block, size: 16),
                  label: Text('编辑黑名单（当前 ${l.blacklistCount} 条）'),
                  onPressed: () async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => CodeListEditorPage(
                            kind: 'black', store: l),
                      ),
                    );
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
            row(
              '启用白名单（名单外拦截）',
              Switch(
                value: l.whitelistEnabled,
                onChanged: (v) => setState(() => l.setWhitelistEnabled(v)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 2),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.verified_user, size: 16),
                  label: Text('编辑白名单（当前 ${l.whitelistCount} 条）'),
                  onPressed: () async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => CodeListEditorPage(
                            kind: 'white', store: l),
                      ),
                    );
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
            Text('同一个码同时出现在两个名单时，以黑名单为准（拦截）。',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: cs.onSurfaceVariant)),

            const SizedBox(height: 8),
            Center(
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('完成'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 开关 + 文本框组合（加前缀 / 加后缀）。
class _ToggleText extends StatelessWidget {
  const _ToggleText({
    required this.enabled,
    required this.controller,
    required this.onEnabled,
    required this.onText,
    required this.hint,
  });

  final bool enabled;
  final TextEditingController controller;
  final ValueChanged<bool> onEnabled;
  final ValueChanged<String> onText;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Switch(value: enabled, onChanged: onEnabled),
        const SizedBox(width: 8),
        SizedBox(
          width: 130,
          child: TextField(
            controller: controller,
            enabled: enabled,
            decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(),
              hintText: hint,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            ),
            onChanged: onText,
          ),
        ),
      ],
    );
  }
}

/// 开关 + 数字框组合（删除前面 / 删除后面）。
class _ToggleNum extends StatelessWidget {
  const _ToggleNum({
    required this.enabled,
    required this.controller,
    required this.onEnabled,
    required this.onCount,
    required this.unit,
  });

  final bool enabled;
  final TextEditingController controller;
  final ValueChanged<bool> onEnabled;
  final ValueChanged<int> onCount;
  final String unit;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Switch(value: enabled, onChanged: onEnabled),
        const SizedBox(width: 8),
        const Text('删除'),
        const SizedBox(width: 8),
        SizedBox(
          width: 64,
          child: TextField(
            controller: controller,
            enabled: enabled,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            ),
            onChanged: (v) => onCount(int.tryParse(v.trim()) ?? 0),
          ),
        ),
        const SizedBox(width: 6),
        Text(unit),
      ],
    );
  }
}
