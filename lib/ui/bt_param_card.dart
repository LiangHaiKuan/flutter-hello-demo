import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/bt_param_store.dart';
import '../data/command_plan.dart';
import '../series/product_series.dart';
import 'config_qr_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 蓝牙参数容器（工作页第三个卡片）
///
/// 自上而下 6 行（用户指定结构）：
///   1. 服务 UUID（完整）
///   2. 发送目标特征 UUID
///   3. 通知特征 UUID
///   4. 指令容器（可多条，每条 6 行）
///   5. 添加（＋）/ 删除（－）指令
///   6. 生成配置二维码 / 扫码导入配置
///
/// 所有改动**自动保存**（按系列隔离），换系列自动换一整套参数。
/// ═══════════════════════════════════════════════════════════════════
class BtParamCard extends StatefulWidget {
  const BtParamCard({
    super.key,
    required this.store,
    required this.series,
    this.indexLabel = '③',
  });

  final BtParamStore store;
  final ProductSeries series;
  final String indexLabel;

  @override
  State<BtParamCard> createState() => _BtParamCardState();
}

class _BtParamCardState extends State<BtParamCard> {
  late final TextEditingController _svcCtl;
  late final TextEditingController _writeCtl;
  late final TextEditingController _ntfCtl;
  bool _expanded = true;

  BtParamStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _svcCtl = TextEditingController(text: _store.serviceUuid);
    _writeCtl = TextEditingController(text: _store.writeUuid);
    _ntfCtl = TextEditingController(text: _store.notifyUuid);
    // 配置是异步从磁盘读的：读完再把输入框同步成真实值，
    // 否则用户看到的是默认 UUID，一改就把已保存的参数覆盖了。
    _store.load().then((_) {
      if (!mounted) return;
      _syncControllers();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _svcCtl.dispose();
    _writeCtl.dispose();
    _ntfCtl.dispose();
    super.dispose();
  }

  /// 导入二维码 / 切换系列后，把输入框同步成 store 里的值。
  void _syncControllers() {
    if (_svcCtl.text != _store.serviceUuid) _svcCtl.text = _store.serviceUuid;
    if (_writeCtl.text != _store.writeUuid) _writeCtl.text = _store.writeUuid;
    if (_ntfCtl.text != _store.notifyUuid) _ntfCtl.text = _store.notifyUuid;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final commands = _store.commands;
        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: cs.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ---------------- 标题 ----------------
                Row(
                  children: [
                    Icon(Icons.tune, size: 20, color: cs.primary),
                    const SizedBox(width: 8),
                    Text('${widget.indexLabel} 蓝牙参数',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _store.summary,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.outline),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: _expanded ? '收起' : '展开',
                      icon: Icon(_expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down),
                      onPressed: () =>
                          setState(() => _expanded = !_expanded),
                    ),
                  ],
                ),
                Text(
                  '本系列专用，改完自动保存；不同系列的参数互不影响',
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
                ),
                const SizedBox(height: 12),

                // ---------------- 1~3 行：三个 UUID（只留图标 + 输入框）----------------
                _UuidField(
                  label: '服务 UUID',
                  hint: '6e400001-b5a3-f393-e0a9-e50e24dcca9e 或短码 FFF0',
                  controller: _svcCtl,
                  onChanged: _store.setServiceUuidSilently,
                  icon: Icons.hub_outlined,
                ),
                const SizedBox(height: 8),
                _UuidField(
                  label: '发送特征 UUID',
                  hint: '6e400002-b5a3-f393-e0a9-e50e24dcca9e',
                  controller: _writeCtl,
                  onChanged: _store.setWriteUuidSilently,
                  icon: Icons.arrow_upward,
                ),
                const SizedBox(height: 8),
                _UuidField(
                  label: '通知特征 UUID',
                  hint: '6e400003-b5a3-f393-e0a9-e50e24dcca9e',
                  controller: _ntfCtl,
                  onChanged: _store.setNotifyUuidSilently,
                  icon: Icons.arrow_downward,
                ),

                const SizedBox(height: 12),
                Divider(height: 1, color: cs.outlineVariant),
                const SizedBox(height: 12),

                // ---------------- 4 行：指令容器（不写说明文字，直接列指令）----------------
                if (_expanded)
                  for (var i = 0; i < commands.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _CommandEditor(
                        key: ObjectKey(commands[i]),
                        index: i,
                        command: commands[i],
                        canDelete: commands.length > 1,
                        onChanged: _store.scheduleSave,
                        onDelete: () {
                          _store.removeCommandAt(i);
                          _syncControllers();
                        },
                        onStateChanged: () => setState(() {}),
                      ),
                    ),

                // ---------------- 5 行：添加 / 删除 ----------------
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('添加指令'),
                      onPressed: () {
                        _store.addCommand();
                        setState(() {});
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.remove, size: 18),
                      label: const Text('删除最后一条'),
                      onPressed: commands.length > 1
                          ? () {
                              _store.removeLastCommand();
                              setState(() {});
                            }
                          : null,
                    ),
                  ],
                ),

                const SizedBox(height: 10),
                Divider(height: 1, color: cs.outlineVariant),
                const SizedBox(height: 12),

                // ---------------- 6 行：二维码（不写说明文字，只留两个按钮）----------------
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.qr_code_2, size: 18),
                      label: const Text('生成配置二维码'),
                      onPressed: () => _openQr(context, ConfigQrTab.show),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.qr_code_scanner, size: 18),
                      label: const Text('扫码导入配置'),
                      onPressed: () => _openQr(context, ConfigQrTab.scan),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _openQr(BuildContext context, ConfigQrTab tab) async {
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ConfigQrPage(
          store: widget.store,
          seriesName: widget.series.displayName,
          initialTab: tab,
        ),
      ),
    );
    if (result == true && mounted) {
      _syncControllers();
      setState(() {});
    }
  }
}

// -------------------- UUID 输入行 --------------------

/// 一行 UUID 输入：不写「第 X 行」之类的说明文字，
/// 只在输入框内用灰色 label + 图标标识，界面更紧凑。
class _UuidField extends StatelessWidget {
  const _UuidField({
    required this.label,
    required this.hint,
    required this.controller,
    required this.onChanged,
    required this.icon,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return TextField(
      controller: controller,
      onChanged: onChanged,
      autocorrect: false,
      enableSuggestions: false,
      style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9a-fA-F\-]')),
      ],
      decoration: InputDecoration(
        isDense: true,
        labelText: label,
        labelStyle: TextStyle(fontSize: 13, color: cs.outline),
        floatingLabelStyle: TextStyle(fontSize: 12, color: cs.primary),
        hintText: hint,
        hintStyle: TextStyle(fontSize: 12, color: cs.outline),
        prefixIcon: Icon(icon, size: 18, color: cs.outline),
        prefixIconConstraints:
            const BoxConstraints(minWidth: 34, minHeight: 34),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        suffixIcon: IconButton(
          tooltip: '清空',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.clear, size: 16),
          onPressed: () {
            controller.clear();
            onChanged('');
          },
        ),
      ),
    );
  }
}

// -------------------- 单条指令容器 --------------------

class _CommandEditor extends StatefulWidget {
  const _CommandEditor({
    super.key,
    required this.index,
    required this.command,
    required this.canDelete,
    required this.onChanged,
    required this.onDelete,
    required this.onStateChanged,
  });

  final int index;
  final SendCommand command;
  final bool canDelete;
  final VoidCallback onChanged;
  final VoidCallback onDelete;

  /// 勾选框 / 格式变化需要重建本条（不影响整页）。
  final VoidCallback onStateChanged;

  @override
  State<_CommandEditor> createState() => _CommandEditorState();
}

class _CommandEditorState extends State<_CommandEditor> {
  late final TextEditingController _nameCtl;
  late final TextEditingController _sendCtl;
  late final TextEditingController _okCtl;
  late final TextEditingController _ngCtl;
  late final TextEditingController _timeoutCtl;
  late final TextEditingController _delayCtl;

  SendCommand get _c => widget.command;

  @override
  void initState() {
    super.initState();
    _nameCtl = TextEditingController(text: _c.name);
    _sendCtl = TextEditingController(text: _c.text);
    _okCtl = TextEditingController(text: _c.successText);
    _ngCtl = TextEditingController(text: _c.failText);
    _timeoutCtl =
        TextEditingController(text: _c.timeoutMs.toString());
    _delayCtl =
        TextEditingController(text: _c.nextDelayMs.toString());
  }

  @override
  void dispose() {
    _nameCtl.dispose();
    _sendCtl.dispose();
    _okCtl.dispose();
    _ngCtl.dispose();
    _timeoutCtl.dispose();
    _delayCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    // 校验提示算一次，标题行和边框共用
    final err = _c.validate(index: widget.index);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: err == null
              ? cs.outlineVariant
              : Colors.orange.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ---- 标题行：指令序号 ｜ 名称（可选）｜ 删除 ----
          Row(
            children: [
              Text('指令 ${widget.index + 1}',
                  style: theme.textTheme.labelLarge
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: TextField(
                    controller: _nameCtl,
                    onChanged: (v) {
                      // 只有「空 ↔ 非空」变化才重建（为了显示/隐藏清空按钮）。
                      // 逐字重建会打断中文输入法的拼音组合，所以别每次都 setState。
                      final wasEmpty = _c.name.isEmpty;
                      _c.name = v;
                      widget.onChanged();
                      if (wasEmpty != v.isEmpty) setState(() {});
                    },
                    textInputAction: TextInputAction.done,
                    style: TextStyle(fontSize: 13, color: cs.onSurface),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '名称（可选，如 开机 / 读版本）',
                      hintStyle: TextStyle(fontSize: 11.5, color: cs.outline),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 9),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      suffixIconConstraints: const BoxConstraints(
                          minWidth: 28, minHeight: 28, maxHeight: 32),
                      suffixIcon: _c.name.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空名称',
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.clear, size: 14),
                              onPressed: () {
                                _nameCtl.clear();
                                _c.name = '';
                                widget.onChanged();
                                setState(() {});
                              },
                            ),
                    ),
                  ),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: widget.canDelete ? '删除这条指令' : '至少要保留一条',
                icon: Icon(Icons.delete_outline,
                    size: 20,
                    color: widget.canDelete ? Colors.red.shade700 : cs.outline),
                onPressed: widget.canDelete ? widget.onDelete : null,
              ),
            ],
          ),
          if (err != null)
            Padding(
              padding: const EdgeInsets.only(left: 2, right: 4, top: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline,
                      size: 13, color: Colors.orange),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      err,
                      style: const TextStyle(
                          fontSize: 11, color: Colors.orange),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),

          // ---- 第1行：下发指令 ----
          TextField(
            controller: _sendCtl,
            onChanged: (v) {
              _c.text = v;
              widget.onChanged();
              setState(() {});
            },
            minLines: 1,
            maxLines: 3,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
            decoration: _dec(
              context,
              label: '① 下发指令',
              hint: _c.format == CmdFormat.hex
                  ? 'FF55AA001D 或 FF 55 AA 00 1D'
                  : 'AT+VER?',
            ),
          ),
          const SizedBox(height: 8),

          // ---- 第2行：成功指令 + 复选框 ----
          _CheckField(
            checked: _c.checkSuccess,
            label: '成功指令',
            hint: _c.format == CmdFormat.hex ? '01' : 'OK',
            controller: _okCtl,
            onCheck: (v) {
              _c.checkSuccess = v;
              widget.onChanged();
              setState(() {});
            },
            onChanged: (v) {
              _c.successText = v;
              widget.onChanged();
            },
            color: Colors.green.shade700,
          ),
          const SizedBox(height: 6),

          // ---- 第3行：失败指令 + 复选框 ----
          _CheckField(
            checked: _c.checkFail,
            label: '失败指令',
            hint: _c.format == CmdFormat.hex ? 'EE' : 'ERROR',
            controller: _ngCtl,
            onCheck: (v) {
              _c.checkFail = v;
              widget.onChanged();
              setState(() {});
            },
            onChanged: (v) {
              _c.failText = v;
              widget.onChanged();
            },
            color: Colors.red.shade700,
          ),
          const SizedBox(height: 8),

          // ---- 第4~6行：超时 / 延时 / 格式 ----
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                flex: 4,
                child: TextField(
                  controller: _timeoutCtl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: (v) {
                    final n = int.tryParse(v);
                    if (n != null && n >= 10) {
                      _c.timeoutMs = n;
                      widget.onChanged();
                    }
                  },
                  style: const TextStyle(fontSize: 13.5),
                  decoration: _dec(context, label: '② 超时', suffix: 'ms'),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 4,
                child: TextField(
                  controller: _delayCtl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: (v) {
                    final n = int.tryParse(v);
                    if (n != null && n >= 0) {
                      _c.nextDelayMs = n;
                      widget.onChanged();
                    }
                  },
                  style: const TextStyle(fontSize: 13.5),
                  decoration: _dec(context, label: '③ 下一条延时', suffix: 'ms'),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 5,
                child: DropdownButtonFormField<CmdFormat>(
                  initialValue: _c.format,
                  isDense: true,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(fontSize: 13.5, color: cs.onSurface),
                  decoration: _dec(context, label: '④ 格式'),
                  items: const [
                    DropdownMenuItem(
                      value: CmdFormat.hex,
                      child: Text('16进制'),
                    ),
                    DropdownMenuItem(
                      value: CmdFormat.ascii,
                      child: Text('ASCII'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    _c.format = v;
                    widget.onChanged();
                    widget.onStateChanged();
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  InputDecoration _dec(
    BuildContext context, {
    required String label,
    String? hint,
    String? suffix,
  }) {
    final cs = Theme.of(context).colorScheme;
    return InputDecoration(
      isDense: true,
      labelText: label,
      labelStyle: TextStyle(fontSize: 12, color: cs.outline),
      hintText: hint,
      hintStyle: TextStyle(fontSize: 12, color: cs.outline),
      suffixText: suffix,
      suffixStyle: TextStyle(fontSize: 11, color: cs.outline),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
    );
  }
}

/// 复选框 + 文本框（成功指令 / 失败指令）。
class _CheckField extends StatelessWidget {
  const _CheckField({
    required this.checked,
    required this.label,
    required this.hint,
    required this.controller,
    required this.onCheck,
    required this.onChanged,
    required this.color,
  });

  final bool checked;
  final String label;
  final String hint;
  final TextEditingController controller;
  final ValueChanged<bool> onCheck;
  final ValueChanged<String> onChanged;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        // 复选框：默认不勾（不匹配该指令）
        SizedBox(
          height: 36,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Checkbox(
                value: checked,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (v) => onCheck(v ?? false),
              ),
              Text(label,
                  style: TextStyle(
                    fontSize: 12,
                    color: checked ? color : cs.outline,
                    fontWeight:
                        checked ? FontWeight.w600 : FontWeight.normal,
                  )),
            ],
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: TextField(
            controller: controller,
            enabled: checked,
            onChanged: onChanged,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: checked ? hint : '不校验',
              hintStyle: TextStyle(fontSize: 12, color: cs.outline),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
        ),
      ],
    );
  }
}
