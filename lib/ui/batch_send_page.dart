import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../ble/ble_permissions.dart';
import '../ble/device_sender.dart';
import '../ble/generic_scanner.dart';
import '../ble/t11_naming.dart';
import '../config/app_constants.dart';
import '../data/bt_param_store.dart';
import '../data/code_list_store.dart';
import '../data/send_record.dart';
import '../data/send_record_store.dart';
import '../queue/send_queue_controller.dart';
import '../series/product_series.dart';
import '../util/voice_announcer.dart';
import 'admin_dialogs.dart';
import 'bt_param_card.dart';
import 'camera_scan_page.dart';
import 'generic_config_card.dart';
import 'generic_device_list_card.dart';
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

/// 某个系列的工作页。
///
/// 两种形态，由 [ProductSeries.useScanList] 决定：
/// - 有码系列：① 扫码输入 ② 数据记录 ③ 蓝牙参数
/// - 通用系列：① 升级配置 ② 蓝牙列表 ③ 数据记录 ④ 蓝牙参数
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

  /// 扫码输入式（有码系列）的设备上限。
  int _maxDeviceCount = kMaxDeviceCount;

  late final SendRecordStore _records =
      SendRecordStore(seriesId: widget.series.id);
  late final BtParamStore _bt = BtParamStore(seriesId: widget.series.id);
  late final ScanInputStore _scanInput =
      ScanInputStore(seriesId: widget.series.id);

  /// 黑白名单（与扫码配置同源，按系列隔离）。
  late final CodeListStore _codeLists =
      CodeListStore(seriesId: widget.series.id);

  // ---- 通用系列（扫描勾选式）----
  final TextEditingController _nameCtl = TextEditingController();
  GenericScanner? _scanner;

  /// 已勾选的设备（MAC → 快照）。用快照而不是引用列表里的对象，
  /// 设备暂时消失在扫描结果里也不会丢掉用户的选择。
  final Map<String, GenericDevice> _selected = {};
  final Set<String> _testing = <String>{};

  bool get _scanList => widget.series.useScanList;

  GenericScanner get _sc => _scanner!;

  @override
  void initState() {
    super.initState();
    _records.load();
    _scanInput.load();
    _codeLists.load();
    if (_scanList) {
      _scanner = GenericScanner();
    }
    _bt.load().then((_) {
      if (!mounted) return;
      _nameCtl.text = _bt.genericName;
      _scanner?.setFilter(
        nameContains: _bt.genericName,
        rssiFloor: _bt.genericMinRssi,
      );
      setState(() {});
    });
  }

  @override
  void dispose() {
    _snCtl.dispose();
    _nameCtl.dispose();
    _scanner?.dispose();
    _queue.dispose();
    _records.dispose();
    _bt.dispose();
    _scanInput.dispose();
    _codeLists.dispose();
    _scroll.dispose();
    super.dispose();
  }

  TargetScanResult get _scan => parseScannedTargets(_snCtl.text, _maxDeviceCount);

  // -------------------- 扫码输入式：预览 / 清空 / 相机 --------------------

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
        builder: (_) => CameraScanPage(
          store: _scanInput,
          codeLists: _codeLists,
        ),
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

  /// 打开「扫码配置」（扫描方式 / 数量过滤 / 码文本处理 / 黑白名单）。
  Future<void> _openScanConfig() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ScanConfigPage(
          store: _scanInput,
          codeLists: _codeLists,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// 黑白名单启用状态摘要（空串 = 都没启用）。
  String _scanListNote() {
    final b = _codeLists.blacklistEnabled;
    final w = _codeLists.whitelistEnabled;
    if (!b && !w) return '';
    final parts = <String>[];
    if (b) parts.add('黑名单 ${_codeLists.blacklistCount} 条（拦截名单内）');
    if (w) parts.add('白名单 ${_codeLists.whitelistCount} 条（只放行名单内）');
    return '黑白名单已启用：${parts.join('；')}';
  }

  // -------------------- 调整上限（两种形态共用）--------------------

  Future<void> _adjustMaxCount() async {
    final current = _scanList ? _bt.genericMaxCount : _maxDeviceCount;
    final selectedCount = _scanList ? _selected.length : 0;

    final ok = await showRcConfirm(
      context,
      title: '调整设备数量上限',
      content: '当前上限：$current 台。\n确定要调整吗？',
    );
    if (!ok || !mounted) return;

    final newMax = await showMaxCountDialog(
      context,
      currentMax: current,
      minAllowed: selectedCount < 1 ? 1 : selectedCount,
      minAllowedHint: '不能小于已勾选的 $selectedCount 台',
    );
    if (newMax == null || !mounted) return;

    if (_scanList) {
      _bt.genericMaxCount = newMax;
    } else {
      setState(() => _maxDeviceCount = newMax);
    }
    _toast('上限已调整为 $newMax 台');
  }

  // -------------------- 通用系列：扫描 / 勾选 / 测试 --------------------

  void _onNameChanged(String value) {
    _bt.setGenericNameSilently(value);
    _sc.setFilter(nameContains: value);
  }

  void _onRssiChanged(int value) {
    _bt.genericMinRssi = value;
    _sc.setFilter(rssiFloor: value);
  }

  Future<void> _startScan() async {
    final err = await BlePermissions.ensureAllGranted();
    if (err != null) {
      if (mounted) _toast(err);
      return;
    }
    if (!mounted) return;
    _sc.setFilter(
      nameContains: _nameCtl.text,
      rssiFloor: _bt.genericMinRssi,
    );
    // 扫描期间保持常亮，避免息屏断蓝牙
    WakelockPlus.enable();
    await _sc.start();
  }

  Future<void> _stopScan() async {
    await _sc.stop();
    WakelockPlus.disable();
  }

  void _toggleDevice(GenericDevice d, bool checked) {
    if (!checked) {
      setState(() => _selected.remove(d.mac));
      return;
    }
    final maxCount = _bt.genericMaxCount;
    if (_selected.length >= maxCount) {
      _showLimitDialog(maxCount);
      return;
    }
    setState(() => _selected[d.mac] = d);
  }

  Future<void> _showLimitDialog(int maxCount) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(children: [
          Icon(Icons.info_outline, size: 22, color: Colors.orange.shade800),
          const SizedBox(width: 8),
          const Text('已达勾选上限'),
        ]),
        content: Text(
          '最多只能勾选 $maxCount 台。\n\n'
          '需要多下几台？先取消勾选几台，'
          '或者到「升级配置」里点「调整上限」。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _testDevice(GenericDevice d) async {
    if (_testing.contains(d.mac)) return;
    setState(() => _testing.add(d.mac));
    final err = await _sc.testConnect(d.mac);
    if (!mounted) return;
    setState(() => _testing.remove(d.mac));
    if (err == null) {
      _toast('已连接「${d.displayName}」并断开，请确认哪台设备有反应');
    } else {
      _toast(err);
    }
  }

  // -------------------- 开始下发 --------------------

  /// 黑白名单过滤：黑名单内 / 不在白名单内 → 拦下（黑名单优先）。
  ({List<String> pass, Map<String, String> blocked}) _filterByCodeLists(
      List<String> codes) {
    final pass = <String>[];
    final blocked = <String, String>{};
    for (final c in codes) {
      final reason = _codeLists.blockReasonFor(c);
      if (reason == null) {
        pass.add(c);
      } else {
        blocked[c] = reason;
      }
    }
    return (pass: pass, blocked: blocked);
  }

  /// 有码被拦下时告知用户，并让用户决定是否下发其余的。
  Future<bool?> _showBlockedDialog(
      Map<String, String> blocked, int passCount) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final cs = theme.colorScheme;
        final entries = blocked.entries.toList();
        const maxShow = 12;
        return AlertDialog(
          title: Row(children: [
            Icon(Icons.shield_outlined, size: 22, color: cs.error),
            const SizedBox(width: 8),
            Text('黑白名单拦下 ${blocked.length} 台'),
          ]),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final e in entries.take(maxShow))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '${e.key}　—　${e.value}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  if (entries.length > maxShow)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('…还有 ${entries.length - maxShow} 台',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: cs.outline)),
                    ),
                  const SizedBox(height: 10),
                  Text(
                    passCount > 0
                        ? '这 ${blocked.length} 台不会下发，其余的 $passCount 台照常下发。'
                        : '所有设备都被拦下了，没有可下发的设备。',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            if (passCount > 0)
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text('只下发 $passCount 台'),
              ),
          ],
        );
      },
    );
  }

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
    if (_scanList) {
      await _startScanListQueue();
      return;
    }

    final scan = _scan;
    if (scan.accepted.isEmpty) {
      _toast('请扫码输入至少一台设备（一行一台）');
      return;
    }

    // ---- 黑白名单：扫码枪直接贴进输入框的码，这里再筛一遍 ----
    final filtered = _filterByCodeLists(scan.accepted);
    if (filtered.blocked.isNotEmpty) {
      final go = await _showBlockedDialog(filtered.blocked, filtered.pass.length);
      if (go != true || !mounted) return;
    }
    if (filtered.pass.isEmpty) {
      _toast('全部设备都被黑白名单拦下了，没有可下发的设备');
      return;
    }

    // ---- 参数必须完全合法才允许进入下发 ----
    final paramErr = _bt.validateAll();
    if (paramErr != null) {
      await _showParamError(paramErr);
      return;
    }

    final built = _buildTargets(filtered.pass);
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

    await _launchQueue(targets, widget.series.connectMode);
  }

  /// 通用系列：把勾选的设备（MAC）交给队列。
  Future<void> _startScanListQueue() async {
    if (_selected.isEmpty) {
      _toast('请先勾选要下发的设备');
      return;
    }
    final paramErr = _bt.validateAll();
    if (paramErr != null) {
      await _showParamError(paramErr);
      return;
    }

    // 扫描会干扰连接，下发前先停掉
    await _stopScan();
    if (!mounted) return;

    final targets = _selected.values
        .map((d) => (target: d.mac, recordId: d.mac))
        .toList(growable: false);
    await _launchQueue(targets, SeriesConnectMode.macExact);
  }

  Future<void> _showParamError(String paramErr) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(children: [
          Icon(Icons.error_outline, size: 22, color: Colors.red),
          SizedBox(width: 8),
          Text('蓝牙参数有误'),
        ]),
        content: Text('$paramErr\n\n请到蓝牙参数里改好再开始。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 权限 → 组装队列 → 建本轮记录 → 推进度页。
  Future<void> _launchQueue(
    List<({String target, String recordId})> targets,
    SeriesConnectMode mode,
  ) async {
    final err = await BlePermissions.ensureAllGranted();
    if (err != null) {
      if (mounted) _toast(err);
      return;
    }
    if (!mounted) return;

    _queue.configure(
      mode: mode,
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
        steps: result.steps,
      ));
    };

    final voiceOn = _bt.voiceEnabled;
    _queue.onDeviceDone = (success, isLast) {
      if (!voiceOn) return;
      VoiceAnnouncer.instance.announce(success ? '成功' : '失败');
      if (isLast) {
        VoiceAnnouncer.instance.announce(
          '全部下发结束',
          minDuration: const Duration(seconds: 3),
        );
      }
    };
    if (voiceOn) VoiceAnnouncer.instance.warmUp();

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
    final recordLabel = _scanList ? '③' : '②';
    final paramLabel = _scanList ? '④' : '③';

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
          // ---- ① 扫码输入 / 通用系列：① 升级配置 + ② 蓝牙列表 ----
          if (_scanList) ...[
            AnimatedBuilder(
              animation: Listenable.merge([_bt, _sc]),
              builder: (context, _) => GenericConfigCard(
                store: _bt,
                nameCtl: _nameCtl,
                scanning: _sc.scanning,
                foundCount: _sc.devices.length,
                selectedCount: _selected.length,
                indexLabel: '①',
                onNameChanged: _onNameChanged,
                onRssiChanged: _onRssiChanged,
                onStartScan: _startScan,
                onStopScan: _stopScan,
                onAdjustMax: _adjustMaxCount,
              ),
            ),
            const SizedBox(height: 16),
            AnimatedBuilder(
              animation: _sc,
              builder: (context, _) {
                final devices = _sc.devices;
                if (devices.isEmpty && _selected.isEmpty) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: GenericDeviceListCard(
                    devices: devices,
                    selected: _selected,
                    testing: _testing,
                    maxCount: _bt.genericMaxCount,
                    canSend: _selected.isNotEmpty,
                    indexLabel: '②',
                    onToggle: _toggleDevice,
                    onTest: _testDevice,
                    onSend: _startQueue,
                  ),
                );
              },
            ),
          ] else if (widget.series.filterReady)
            AnimatedBuilder(
              animation: _codeLists,
              builder: (context, _) => _TargetInputCard(
                controller: _snCtl,
                maxCount: _maxDeviceCount,
                isCustomMax: _maxDeviceCount != kMaxDeviceCount,
                hint: widget.series.scanHint,
                listNote: _scanListNote(),
                onPreview: _previewScan,
                onAdjustMax: _adjustMaxCount,
                onClear: _clearInput,
                onCameraScan: _openCameraScan,
                onScanConfig: _openScanConfig,
              ),
            )
          else
            _PlaceholderCard(seriesName: widget.series.displayName),
          if (!_scanList) const SizedBox(height: 16),

          // ---- 数据记录（无记录时隐藏）----
          AnimatedBuilder(
            animation: _records,
            builder: (context, _) {
              if (_records.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: RecordTableCard(store: _records, indexLabel: recordLabel),
              );
            },
          ),

          // ---- 蓝牙参数 ----
          BtParamCard(store: _bt, series: widget.series, indexLabel: paramLabel),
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
                  '勾选了「成功指令」就必须填通知特征 UUID，否则参数校验不通过',
                  '没勾校验也会记录设备真实回包——前提是填了通知特征 UUID（不填就收不到）',
                  if (!_scanList && widget.series.filterReady)
                    '扫码配置里可启用黑名单 / 白名单：被拦下的码不下发',
                  if (_scanList)
                    '通用系列没有 SM 码：靠「蓝牙名称 + 信号下限」圈定设备，勾选后才下发'
                  else if (!widget.series.filterReady)
                    '本系列连接策略待适配：界面可配，暂不能开始下发',
                  '每台结果会语音播报；全部结束播「全部下发结束」',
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
              if (_scanList) {
                final n = _selected.length;
                return FilledButton.icon(
                  icon: const Icon(Icons.send),
                  label: Text(n > 0 ? '开始批量下发（$n 台）' : '请先在蓝牙列表勾选设备'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    textStyle: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  onPressed: n > 0 ? _startQueue : null,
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
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_scanList) ...[
                const Text('1. ① 升级配置：填蓝牙名称（留空=不过滤）、拖信号强度下限，点「开始搜索」。'),
                const Text('2. ② 蓝牙列表：每台一行，勾选后点「一键下发」；「测试一下」会让设备连上 0.5 秒再断开，靠设备反应认人。'),
                const Text('3. ④ 蓝牙参数：填服务 UUID / 发送特征 / 通知特征，再配指令列表。'),
                const Text('4. 勾选台数受上限限制，超了会弹提示。'),
                const Text('5. 每台结果写进 ③ 数据记录，可导出 CSV；成功/失败会语音播报。'),
              ] else ...[
                const Text('1. ① 扫码输入：扫码枪一行扫一台（自带回车），扫完点「识别预览」核对台数。'),
                const Text('2. ③ 蓝牙参数：填服务 UUID / 发送特征 / 通知特征，再配指令列表。'),
                const Text('3. 每条指令：下发 → 可选「成功指令」「失败指令」校验 → 等下一条延时 → 下一条。'),
                const Text('4. 点「开始批量下发」后逐台执行：连接 → 发现服务 → 订阅通知 → 下发校验 → 断开 → 下一台。'),
                const Text('5. 每台结果写进 ② 数据记录，可导出 CSV；成功/失败会语音播报。'),
              ],
              const SizedBox(height: 8),
              const Text('说明：'),
              const Text('• 参数不合法（UUID 没填、指令为空、勾了校验却留空文本）不允许进入下发；'),
              const Text('• 16 进制指令带不带空格都行：FF55AA001D 与 FF 55 AA 00 1D 等效；'),
              const Text('• 同一时刻只处理一台设备（BLE 限制）；'),
              const Text('• 每个系列各有一套参数，互不影响；换配置可用二维码分享。'),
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
    required this.onScanConfig,
    this.listNote = '',
  });

  final TextEditingController controller;
  final int maxCount;
  final bool isCustomMax;

  /// 各系列不同的输入示例。
  final String hint;

  /// 黑白名单启用状态摘要（空串 = 隐藏该行）。
  final String listNote;
  final VoidCallback onPreview;
  final VoidCallback onAdjustMax;
  final VoidCallback onClear;
  final VoidCallback onCameraScan;
  final VoidCallback onScanConfig;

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
                    Text('① 扫码输入设备',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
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
                if (listNote.isNotEmpty)
                  _Hint(
                    color: Colors.orange.shade800,
                    icon: Icons.shield_outlined,
                    text: '$listNote（点「扫码配置」可改）',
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
                        isCustomMax
                            ? Icons.lock_open_outlined
                            : Icons.lock_outline,
                        size: 18,
                      ),
                      label: Text(isCustomMax ? '上限 $maxCount（已改）' : '调整上限'),
                      onPressed: onAdjustMax,
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('扫码配置'),
                      onPressed: onScanConfig,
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
                    '蓝牙参数可以照常配置、保存、生成二维码。',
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
