import 'package:flutter/material.dart';

import '../ble/ble_permissions.dart';
import '../ble/device_sender.dart';
import '../ble/t11_naming.dart';
import '../config/app_constants.dart';
import '../data/bt_param_store.dart';
import '../data/scan_input_store.dart';
import '../data/send_record.dart';
import '../data/send_record_store.dart';
import '../queue/send_queue_controller.dart';
import '../series/product_series.dart';
import '../util/voice_announcer.dart';
import 'bt_param_card.dart';
import 'camera_scan_page.dart';
import 'record_table_card.dart';
import 'send_progress_page.dart';

/// 扫码识别结果：把多行文本解析成「按顺序下发的目标列表」。
class TargetScanResult {
  const TargetScanResult({
    required this.accepted,
    required this.validAll,
    required this.duplicates,
  });

  /// 实际参与下发的目标（去重后按输入顺序取前 maxCount 个）。
  final List<String> accepted;

  /// 全部合法目标（去重、未截断）。
  final List<String> validAll;

  /// 因重复被跳过的目标。
  final List<String> duplicates;

  int get overflow => validAll.length - accepted.length;
  int get total => validAll.length;
}

/// 解析扫码枪输入的多行文本 → 目标列表。
///
/// 规则：一行一台；换行 / 制表 / 空格都算分隔符；去重且保持输入顺序；
/// 超过 [maxCount] 的部分丢弃。**不限定格式**（各系列目标形态不同：
/// SN / 蓝牙名 / MAC），格式正确性交给各系列的连接策略把关。
TargetScanResult parseScannedTargets(String raw, int maxCount) {
  final lines =
      raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final duplicates = <String>[];
  final seen = <String>{};
  final validAll = <String>[];

  for (final line in lines) {
    for (final token in line.trim().split(RegExp(r'\s+'))) {
      if (token.isEmpty) continue;
      if (seen.add(token)) {
        validAll.add(token);
      } else {
        duplicates.add(token);
      }
    }
  }

  final accepted = maxCount <= 0
      ? const <String>[]
      : validAll.take(maxCount).toList(growable: false);
  return TargetScanResult(
    accepted: accepted,
    validAll: validAll,
    duplicates: duplicates,
  );
}

/// 某个系列的工作页：① 扫码输入 ② 数据记录 ③ 蓝牙参数。
class BatchSendPage extends StatefulWidget {
  const BatchSendPage({super.key, required this.series});

  final ProductSeries series;

  @override
  State<BatchSendPage> createState() => _BatchSendPageState();
}

class _BatchSendPageState extends State<BatchSendPage> {
  final TextEditingController _snCtl = TextEditingController();
  final SendQueueController _queue = SendQueueController();
  final ScrollController _scroll = ScrollController();

  int _maxDeviceCount = kMaxDeviceCount;

  late final SendRecordStore _records =
      SendRecordStore(seriesId: widget.series.id);
  late final BtParamStore _bt = BtParamStore(seriesId: widget.series.id);
  late final ScanInputStore _scanInput =
      ScanInputStore(seriesId: widget.series.id);

  /// 语音播报开关（每台结束播报成功/失败）。
  bool _voiceEnabled = true;

  @override
  void initState() {
    super.initState();
    _records.load();
    _bt.load();
    _scanInput.load();
  }

  @override
  void dispose() {
    _snCtl.dispose();
    _queue.dispose();
    _records.dispose();
    _bt.dispose();
    _scanInput.dispose();
    _scroll.dispose();
    super.dispose();
  }

  TargetScanResult get _scan => parseScannedTargets(_snCtl.text, _maxDeviceCount);

  // -------------------- 扫码输入相关 --------------------

  Future<void> _previewScan() async {
    final scan = _scan;
    if (scan.accepted.isEmpty && scan.duplicates.isEmpty) {
      _toast('请先扫码输入设备（一行一台）');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final cs = theme.colorScheme;
        return AlertDialog(
          title: Row(children: [
            const Icon(Icons.fact_check_outlined, size: 22),
            const SizedBox(width: 8),
            Text('识别到 ${scan.accepted.length} 台'),
          ]),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (scan.overflow > 0) ...[
                    Text(
                      '共 ${scan.total} 台，超过上限 $_maxDeviceCount 台：'
                      '只下发前 $_maxDeviceCount 台，后 ${scan.overflow} 台丢弃。',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: Colors.orange),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (scan.accepted.isEmpty)
                    const Text('没有可下发的设备')
                  else
                    ...List.generate(scan.accepted.length, (i) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 26,
                              child: Text('${i + 1}.',
                                  style: TextStyle(color: cs.outline)),
                            ),
                            Expanded(
                              child: Text(
                                scan.accepted[i],
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  letterSpacing: 1,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }

  void _clearInput() {
    _snCtl.clear();
    setState(() {});
  }

  Future<void> _openCameraScan() async {
    final codes = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(
        builder: (_) => CameraScanPage(store: _scanInput),
      ),
    );
    if (codes == null || codes.isEmpty || !mounted) return;
    setState(() {
      final buf = StringBuffer(_snCtl.text);
      for (final code in codes) {
        if (buf.isNotEmpty) buf.writeln();
        buf.write(code);
      }
      _snCtl.text = buf.toString();
    });
    _toast('📷 已推送 ${codes.length} 个到扫码输入框');
  }

  Future<void> _adjustMaxCount() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('调整设备数量上限'),
        content: Text('当前上限：$_maxDeviceCount 台。\n确定要调整吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('调整'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final ctl = TextEditingController(text: _maxDeviceCount.toString());
    final newMax = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新的上限（台）'),
        content: TextField(
          controller: ctl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            helperText: '建议 5~20，太多会影响节拍',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(ctx).pop(int.tryParse(ctl.text.trim())),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (newMax == null || newMax == _maxDeviceCount || !mounted) return;
    setState(() => _maxDeviceCount = newMax < 1 ? 1 : (newMax > 200 ? 200 : newMax));
    _toast('上限已调整为 $_maxDeviceCount 台');
  }

  // -------------------- 开始下发 --------------------

  /// 把扫码内容按系列的连接策略归一化成「目标 + 记录标识」。
  ({List<({String target, String recordId})>? targets, String? error})
      _buildTargets(List<String> accepted) {
    final mode = widget.series.connectMode;
    final smPrefix = widget.series.defaultSmPrefix;
    final out = <({String target, String recordId})>[];
    final seen = <String>{};

    for (final token in accepted) {
      switch (mode) {
        case SeriesConnectMode.snBroadcast:
          if (!seen.add(token)) continue;
          out.add((target: token, recordId: token));
          break;
        case SeriesConnectMode.bleNamePrefix:
          final tail = T11Naming.extractTail(token, smPrefix);
          if (tail == null) {
            return (targets: null, error: '识别不了这一行：「$token」（去掉前缀后没有尾号）');
          }
          if (!seen.add(tail)) continue;
          out.add((
            target: T11Naming.bleName(tail),
            recordId: T11Naming.fullSm(tail, smPrefix),
          ));
          break;
        case SeriesConnectMode.bleNameExact:
          final name = token.trim();
          if (name.isEmpty) {
            return (targets: null, error: '有一行是空的，检查一下输入');
          }
          if (!seen.add(name.toUpperCase())) continue;
          out.add((target: name, recordId: name));
          break;
        case SeriesConnectMode.macExact:
          if (!looksLikeMac(token)) {
            return (
              targets: null,
              error: '「$token」不像 MAC（应形如 AA:BB:CC:DD:EE:FF）'
            );
          }
          final mac = normalizeMac(token);
          if (!seen.add(mac)) continue;
          out.add((target: mac, recordId: mac));
          break;
      }
    }
    if (out.isEmpty) {
      return (targets: null, error: '没有可下发的设备');
    }
    return (targets: out, error: null);
  }

  Future<void> _startQueue() async {
    if (!widget.series.filterReady) {
      _toast('${widget.series.displayName} 的连接策略还没适配，暂不能下发');
      return;
    }
    final scan = _scan;
    if (scan.accepted.isEmpty) {
      _toast('请扫码输入至少一台设备（一行一台）');
      return;
    }

    // ---- 参数必须完全合法才允许进入下发 ----
    final paramErr = _bt.validateAll();
    if (paramErr != null) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(children: [
            Icon(Icons.error_outline, size: 22, color: Colors.red),
            SizedBox(width: 8),
            Text('蓝牙参数有误'),
          ]),
          content: Text('$paramErr\n\n请到 ③ 蓝牙参数里改好再开始。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }

    final built = _buildTargets(scan.accepted);
    if (built.targets == null) {
      _toast(built.error ?? '输入有误');
      return;
    }
    final targets = built.targets!;

    // 超上限告知
    if (scan.overflow > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(children: [
            Icon(Icons.warning_amber_rounded, size: 22),
            SizedBox(width: 8),
            Text('超出设备上限'),
          ]),
          content: Text(
            '共识别到 ${scan.total} 台，当前上限 $_maxDeviceCount 台。\n\n'
            '本次只下发前 $_maxDeviceCount 台（按扫码顺序），'
            '后 ${scan.overflow} 台会被丢弃。\n\n是否继续？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('继续下发'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    // 权限
    final err = await BlePermissions.ensureAllGranted();
    if (err != null) {
      if (mounted) _toast(err);
      return;
    }
    if (!mounted) return;

    // 组装队列
    _queue.configure(
      mode: widget.series.connectMode,
      serviceUuid: _bt.serviceUuid,
      writeUuid: _bt.writeUuid,
      notifyUuid: _bt.notifyUuid,
      commands: _bt.commands,
      smPrefix: widget.series.defaultSmPrefix,
    );
    _queue.setTargets(targets);

    // 本轮记录：点一次开始 = 一张新表
    _records.beginRound(_bt.summary);

    _queue.onDeviceFinished = (task, result) async {
      final reply = result.replies.lastWhere(
        (r) => r.isNotEmpty,
        orElse: () => '',
      );
      await _records.addRecord(SendRecord(
        target: task.recordId,
        success: result.success,
        reason: result.errorMessage ?? '',
        sentCount: result.sentCount,
        totalCount: result.totalCount,
        timeText: _nowText(),
        durationMs: result.durationMs,
        replyHex: reply,
        mac: result.mac,
      ));
    };

    _queue.onDeviceDone = (success, isLast) {
      if (!_voiceEnabled) return;
      VoiceAnnouncer.instance.announce(success ? '成功' : '失败');
      if (isLast) {
        VoiceAnnouncer.instance.announce(
          '全部下发结束',
          minDuration: const Duration(seconds: 3),
        );
      }
    };
    if (_voiceEnabled) VoiceAnnouncer.instance.warmUp();

    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SendProgressPage(
          queue: _queue,
          seriesName: widget.series.displayName,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  static String _nowText() {
    final t = DateTime.now();
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${p2(t.month)}-${p2(t.day)} '
        '${p2(t.hour)}:${p2(t.minute)}:${p2(t.second)}';
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.series.pageTitle ??
            '${widget.series.displayName}批量下发指令'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: '使用说明',
            icon: const Icon(Icons.help_outline),
            onPressed: _showHelp,
          ),
        ],
      ),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        children: [
          // ---- ① 扫码输入 ----
          if (widget.series.filterReady)
            _TargetInputCard(
              controller: _snCtl,
              maxCount: _maxDeviceCount,
              isCustomMax: _maxDeviceCount != kMaxDeviceCount,
              hint: widget.series.scanHint,
              onPreview: _previewScan,
              onAdjustMax: _adjustMaxCount,
              onClear: _clearInput,
              onCameraScan: _openCameraScan,
            )
          else
            _PlaceholderCard(seriesName: widget.series.displayName),
          const SizedBox(height: 16),

          // ---- ② 数据记录（无记录时隐藏）----
          AnimatedBuilder(
            animation: _records,
            builder: (context, _) {
              if (_records.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: RecordTableCard(store: _records, indexLabel: '②'),
              );
            },
          ),

          // ---- ③ 蓝牙参数 ----
          BtParamCard(store: _bt, series: widget.series, indexLabel: '③'),
          const SizedBox(height: 16),

          // ---- 注意事项 ----
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.errorContainer.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: cs.error.withValues(alpha: 0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        color: cs.error, size: 18),
                    const SizedBox(width: 6),
                    Text('注意事项',
                        style: theme.textTheme.labelLarge
                            ?.copyWith(color: cs.onErrorContainer)),
                  ],
                ),
                const SizedBox(height: 8),
                for (final tip in <String>[
                  '设备须开机、电量充足，且在蓝牙范围内（约 5m 内）',
                  '每台流程：连接 → 发现服务 → 订阅通知 → 逐条下发校验 → 主动断开 → 下一台',
                  '只要有一条指令校验不通过，这一台立即判失败并断开，不影响队列继续下一台',
                  '「超时时间」是等回包的最长时间；「下一条延时」是两条指令之间的间隔',
                  '勾选了「成功指令」就必须填第 3 行通知特征 UUID，否则参数校验不通过',
                  if (!widget.series.filterReady)
                    '本系列连接策略待适配：界面可配，暂不能开始下发',
                  '成功/失败会语音播报；全部结束播「全部下发结束」',
                ])
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('• ',
                            style: TextStyle(color: cs.error, fontSize: 13)),
                        Expanded(
                          child: Text(
                            tip,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: cs.onErrorContainer),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            border: Border(top: BorderSide(color: cs.outlineVariant)),
          ),
          child: AnimatedBuilder(
            animation: _snCtl,
            builder: (context, _) {
              if (!widget.series.filterReady) {
                return FilledButton.icon(
                  icon: const Icon(Icons.construction),
                  label: Text('${widget.series.displayName} 连接策略待适配'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    textStyle: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  onPressed: null,
                );
              }
              final count = _scan.accepted.length;
              final canStart = count > 0;
              return FilledButton.icon(
                icon: const Icon(Icons.play_arrow),
                label: Text(canStart ? '开始批量下发（$count 台）' : '开始批量下发'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  textStyle:
                      const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                onPressed: canStart ? _startQueue : null,
              );
            },
          ),
        ),
      ),
    );
  }

  void _showHelp() {
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('使用说明'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('1. ① 扫码输入：扫码枪一行扫一台（自带回车），扫完点「识别预览」核对台数。'),
              Text('2. ③ 蓝牙参数：填服务 UUID / 发送特征 / 通知特征，再配指令列表。'),
              Text('3. 每条指令：下发 → 可选「成功指令」「失败指令」校验 → 等下一条延时 → 下一条。'),
              Text('4. 点「开始批量下发」后逐台执行：连接 → 发现服务 → 订阅通知 → 下发校验 → 断开 → 下一台。'),
              Text('5. 每台结果写进 ② 数据记录，可导出 CSV；成功/失败会语音播报。'),
              SizedBox(height: 8),
              Text('说明：'),
              Text('• 参数不合法（UUID 没填、指令为空、勾了校验却留空文本）不允许进入下发；'),
              Text('• 同一时刻只处理一台设备（BLE 限制）；'),
              Text('• 每个系列各有一套参数，互不影响；换配置可用二维码分享。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}

// -------------------- ① 扫码输入卡片 --------------------

class _TargetInputCard extends StatelessWidget {
  const _TargetInputCard({
    required this.controller,
    required this.maxCount,
    required this.isCustomMax,
    required this.hint,
    required this.onPreview,
    required this.onAdjustMax,
    required this.onClear,
    required this.onCameraScan,
  });

  final TextEditingController controller;
  final int maxCount;
  final bool isCustomMax;

  /// 各系列不同的输入示例。
  final String hint;
  final VoidCallback onPreview;
  final VoidCallback onAdjustMax;
  final VoidCallback onClear;
  final VoidCallback onCameraScan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            final scan = parseScannedTargets(controller.text, maxCount);
            final hasText = controller.text.trim().isNotEmpty;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.qr_code_scanner, size: 20, color: cs.primary),
                    const SizedBox(width: 8),
                    Text('① 扫码输入设备', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: scan.accepted.isEmpty
                            ? cs.surfaceContainerHighest
                            : cs.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '已识别 ${scan.accepted.length}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scan.accepted.isEmpty
                              ? cs.outline
                              : cs.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '扫码枪一行扫一台（自带回车自动换行）；'
                  '按扫码顺序取前 $maxCount 台下发，多出的自动丢弃',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: controller,
                  minLines: 6,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 15,
                    height: 1.6,
                    letterSpacing: 1,
                  ),
                  decoration: InputDecoration(
                    hintText: '在这里连续扫码，一行一台\n\n$hint',
                    hintStyle: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      letterSpacing: 0,
                      color: cs.outline.withValues(alpha: 0.8),
                    ),
                    contentPadding: const EdgeInsets.all(12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: cs.outlineVariant),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: cs.primary, width: 1.5),
                    ),
                  ),
                ),
                if (scan.overflow > 0)
                  _Hint(
                    color: Colors.orange,
                    icon: Icons.warning_amber_rounded,
                    text: '共扫到 ${scan.total} 台，超过上限 $maxCount 台：'
                        '只下发前 $maxCount 台，后 ${scan.overflow} 台将被丢弃',
                  ),
                if (scan.duplicates.isNotEmpty)
                  _Hint(
                    color: Colors.orange,
                    icon: Icons.content_copy,
                    text: '有 ${scan.duplicates.length} 个重复扫码，已自动去重',
                  ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.fact_check_outlined, size: 18),
                      label: const Text('识别预览'),
                      onPressed: onPreview,
                    ),
                    FilledButton.icon(
                      icon: const Icon(Icons.photo_camera_outlined, size: 18),
                      label: const Text('扫码输入'),
                      onPressed: onCameraScan,
                    ),
                    TextButton.icon(
                      icon: Icon(
                        isCustomMax ? Icons.lock_open_outlined : Icons.lock_outline,
                        size: 18,
                      ),
                      label: Text(isCustomMax ? '上限 $maxCount（已改）' : '调整上限'),
                      onPressed: onAdjustMax,
                    ),
                    if (hasText)
                      TextButton.icon(
                        icon: const Icon(Icons.delete_sweep, size: 18),
                        label: const Text('清空'),
                        onPressed: onClear,
                      ),
                    Text('${scan.accepted.length} / 上限 $maxCount 台',
                        style: theme.textTheme.bodySmall),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.color, required this.icon, required this.text});

  final Color color;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, color: color, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

/// 连接策略未适配系列的占坑卡片。
class _PlaceholderCard extends StatelessWidget {
  const _PlaceholderCard({required this.seriesName});

  final String seriesName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final warn = Colors.orange.shade800;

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
            Row(
              children: [
                Icon(Icons.qr_code_scanner, size: 20, color: cs.outline),
                const SizedBox(width: 8),
                Text('① 扫码输入设备',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.45)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.construction, size: 18, color: warn),
                      const SizedBox(width: 6),
                      Text('占坑使用',
                          style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700, color: warn)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '$seriesName 的广播包 / 蓝牙命名规则还没适配，暂时不能扫码下发。\n'
                    '③ 蓝牙参数可以照常配置、保存、生成二维码。',
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
