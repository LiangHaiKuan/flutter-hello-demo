import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../ble/ble_permissions.dart';
import '../ble/ota_runner.dart';
import '../config/ota_config.dart';
import '../data/record_store.dart';
import '../queue/ota_queue_controller.dart';
import '../series/product_series.dart';
import '../util/voice_announcer.dart';
import 'admin_dialogs.dart';
import 'firmware_card.dart';
import 'queue_progress_page.dart';
import 'record_table_card.dart';

/// ═════════════════════════════════════════════════════════════════
/// R4-7 系列工作首页（按蓝牙名称扫描批量升级）。
///
/// 【特殊模块 / 已隔离】R4-7 的 SM 码不在广播包里，定位方式和其它系列
/// 完全不同，暂时没有统一的抽象思路，所以**刻意不接入新的通用架构**：
/// 本文件的逻辑保持原样，不和 SN 类系列 / 通用系列共用页面逻辑。
/// 只共用无状态的展示组件（FirmwareCard / RecordTableCard）与输出端
/// （OtaRunner / RecordStore / VoiceAnnouncer）。改动其它系列时请勿动这里。
///
/// R4-7（WeCom Note 等）广播为信标格式、不含 SN，设备身份即蓝牙名称：
/// 顶部输入名称 → 连续扫描同名设备（每轮 10s、按 MAC 去重、上限可调）→
/// 逐台按 MAC 直连 OTA（keepConnection：传输完成即成功，连接由设备控制）。
///
/// OTA 传输协议与 A4 完全一致（TeLink），仅扫描过滤不同。
/// 数据记录独立存放（seriesId = 'R4_7'）。
/// ═════════════════════════════════════════════════════════════════
class R4_7HomePage extends StatefulWidget {
  const R4_7HomePage({super.key, required this.series});

  final ProductSeries series;

  @override
  State<R4_7HomePage> createState() => _R4_7HomePageState();
}

class _R4_7HomePageState extends State<R4_7HomePage> {
  static const Duration _roundTimeout = Duration(seconds: 10);

  late final TextEditingController _nameCtl;
  final OtaQueueController _queue = OtaQueueController();
  final RecordStore _records = RecordStore(seriesId: 'R4_7');
  final OtaConfig _config = OtaConfig(seriesId: 'R4_7');

  final Map<String, String> _devices = {}; // mac -> name（跨轮去重累计，保序）
  bool _scanning = false;
  int _remainingSeconds = 0;
  int _maxCount = kDefaultScanMaxCount;
  Timer? _countdownTimer;
  Completer<void>? _cancelSignal;
  Future<void>? _currentRound;

  ByteData? _firmware;
  String? _firmwareName;
  int? _firmwareSize;

  @override
  void initState() {
    super.initState();
    _nameCtl = TextEditingController(text: 'WeCom Note');
    _records.load();
    _config.load();
    // 扫描期间保持常亮，避免息屏中断蓝牙（进页面即可能开始扫描）
    WakelockPlus.enable();
  }

  @override
  void dispose() {
    _stopScan();
    _countdownTimer?.cancel();
    _nameCtl.dispose();
    _queue.dispose();
    _records.dispose();
    _config.dispose();
    WakelockPlus.disable();
    super.dispose();
  }

  // -------------------- 固件 --------------------

  Future<void> _pickFirmware() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['bin'],
      withData: true,
    );
    if (result == null || result.files.single.bytes == null) return;
    // file_picker 的 bytes 可能是带 offset 的 view，做一份连续拷贝保证协议层取数正确
    final bytes = Uint8List.fromList(result.files.single.bytes!);
    setState(() {
      _firmware = ByteData.sublistView(bytes);
      _firmwareName = result.files.single.name;
      _firmwareSize = bytes.length;
    });
    _queue.setFirmware(_firmware!);
  }

  // -------------------- 扫描 --------------------

  Future<void> _toggleScan() async {
    if (_scanning) {
      _stopScan();
      setState(() => _scanning = false);
      return;
    }
    if (_nameCtl.text.trim().isEmpty) {
      _toast('请输入蓝牙设备名称');
      return;
    }
    if (_devices.length >= _maxCount) {
      _toast('已达 $_maxCount 台上限，可「调整上限」后继续扫描');
      return;
    }
    await _scanOnce();
  }

  /// 扫描一轮：[_roundTimeout] 倒计时内收集同名设备，到时即停；
  /// 收满上限或手动停止会提前结束。需要继续时由用户再点「继续扫描」。
  Future<void> _scanOnce() async {
    setState(() => _scanning = true);
    _cancelSignal = Completer<void>();
    _startCountdown();
    _currentRound = OtaRunner.scanDevicesByName(
      _nameCtl.text.trim(),
      timeout: _roundTimeout,
      maxCount: _maxCount - _devices.length, // 剩余容量
      onFound: (name, mac) {
        if (!mounted || _devices.containsKey(mac)) return;
        if (_devices.length >= _maxCount) return; // 超上限丢弃
        setState(() => _devices[mac] = name);
      },
      cancelSignal: _cancelSignal!.future,
    );
    await _currentRound;
    if (!mounted) return;
    if (_devices.length >= _maxCount) {
      _toast('已达 $_maxCount 台上限');
    }
    setState(() => _scanning = false);
  }

  /// 停止扫描：立即结束当前轮（取消信号 + 停 BLE 扫描）。
  void _stopScan() {
    if (!(_cancelSignal?.isCompleted ?? true)) {
      _cancelSignal!.complete();
    }
    OtaRunner.cancelScan();
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    setState(() => _remainingSeconds = _roundTimeout.inSeconds);
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted || !_scanning) return;
      if (_remainingSeconds > 0) setState(() => _remainingSeconds--);
      if (_remainingSeconds == 0) t.cancel();
    });
  }

  // -------------------- 上限调整（二次确认） --------------------

  Future<void> _adjustMax() async {
    final ok = await showRcConfirm(
      context,
      title: '调整设备数量上限',
      content: '当前上限：$_maxCount 台。\n确定要调整吗？',
    );
    if (!ok || !mounted) return;

    final newMax = await showMaxCountDialog(
      context,
      currentMax: _maxCount,
      minAllowed: _devices.length,
      minAllowedHint: '不能小于已发现的 ${_devices.length} 台',
    );
    if (newMax == null || !mounted) return;
    setState(() => _maxCount = newMax);
    _toast('上限已调整为 $newMax 台');
  }

  // -------------------- 开始升级 --------------------

  Future<void> _beginOta() async {
    if (_devices.isEmpty) return;
    if (_scanning) {
      // 先等当前轮完全收尾（其内部会 stopScan），避免干扰进度页的扫描
      _stopScan();
      await _currentRound;
      if (!mounted) return;
      setState(() => _scanning = false);
    }
    if (_firmware == null) {
      _toast('请先选择固件 .bin 文件');
      return;
    }

    final err = await BlePermissions.ensureAllGranted();
    if (err != null) {
      _toast(err);
      return;
    }
    if (!mounted) return;

    _queue.setNameDeviceTargets(
      _devices.entries.map((e) => (name: e.value, mac: e.key)).toList(),
    );

    // 数据记录：本轮 = 一张新表（R4-7 独立存储，与其它系列互不影响）
    _records.beginRound(_firmwareName ?? '');
    _queue.onDeviceFinished = (task, result) =>
        _records.addFromResult(task.sn, result);

    // 语音播报：每台结束播「成功/失败」，最后一台再播「全部OTA结束」
    _queue.onDeviceDone = (success, isLast) {
      if (!_config.voiceEnabled) return;
      VoiceAnnouncer.instance.announce(success ? '成功' : '失败');
      if (isLast) {
        VoiceAnnouncer.instance.announce(
          '全部OTA结束',
          minDuration: const Duration(seconds: 3),
        );
      }
    };
    if (_config.voiceEnabled) {
      VoiceAnnouncer.instance.warmUp();
    }

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => QueueProgressPage(
          queue: _queue,
          firmwareName: _firmwareName ?? '',
        ),
      ),
    );
  }

  // -------------------- UI --------------------

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final found = _devices.length;
    final isCustomMax = _maxCount != kDefaultScanMaxCount;

    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.series.displayName}批量OTA升级工具'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: '使用说明',
            icon: const Icon(Icons.help_outline),
            onPressed: () => _showHelp(context),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        children: [
          // ---- 固件选择 ----
          FirmwareCard(
            firmwareName: _firmwareName,
            firmwareSize: _firmwareSize,
            onPick: _pickFirmware,
          ),
          const SizedBox(height: 16),

          // ---- 扫描 ----
          Card(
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
                      Icon(Icons.electrical_services,
                          size: 20, color: cs.primary),
                      const SizedBox(width: 8),
                      Text('② 扫描设备（按蓝牙名称）',
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _nameCtl,
                    enabled: !_scanning, // 扫描中锁定名称，避免中途换目标
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '如 WeCom Note',
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10)),
                      prefixIcon:
                          const Icon(Icons.bluetooth_searching, size: 20),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _scanning
                            ? FilledButton.tonalIcon(
                                onPressed: _toggleScan,
                                icon: const Icon(Icons.stop_circle_outlined),
                                label: const Text('停止扫描'),
                              )
                            : FilledButton.tonalIcon(
                                onPressed: _toggleScan,
                                icon: const Icon(Icons.play_arrow),
                                label: Text(found > 0 ? '继续扫描' : '开始扫描'),
                              ),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        icon: Icon(
                          isCustomMax
                              ? Icons.lock_open_outlined
                              : Icons.lock_outline,
                          size: 18,
                        ),
                        label: Text(isCustomMax
                            ? '上限 $_maxCount（已改）'
                            : '调整上限'),
                        onPressed: _adjustMax,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _scanning
                        ? '已发现 $found/$_maxCount 台 · 剩余 ${_remainingSeconds}s'
                        : '已发现 $found/$_maxCount 台（按 MAC 去重）',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.outline),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // ---- 已发现设备列表 ----
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: cs.outlineVariant),
            ),
            child: found == 0
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(
                      child: Text(
                        _scanning ? '正在扫描同名设备…' : '暂未发现设备，点「开始扫描」',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.outline),
                      ),
                    ),
                  )
                : Column(
                    children: [
                      for (var i = 0; i < found; i++)
                        ListTile(
                          leading: CircleAvatar(
                            radius: 14,
                            backgroundColor: cs.primaryContainer,
                            child: Text('${i + 1}',
                                style: const TextStyle(fontSize: 12)),
                          ),
                          title: Text(_devices.values.elementAt(i)),
                          subtitle: Text(
                            _devices.keys.elementAt(i),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.grey,
                            ),
                          ),
                          trailing: IconButton(
                            tooltip: _scanning ? '扫描中不可移除' : '移除该设备',
                            icon: Icon(
                              Icons.remove_circle_outline,
                              size: 22,
                              color: _scanning
                                  ? cs.surfaceContainerHighest
                                  : cs.error,
                            ),
                            onPressed: _scanning
                                ? null
                                : () => setState(() => _devices.remove(
                                    _devices.keys.elementAt(i))),
                          ),
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 16),

          // ---- 数据记录（R4-7 独立）----
          AnimatedBuilder(
            animation: _records,
            builder: (context, _) {
              if (_records.isEmpty) return const SizedBox.shrink();
              return RecordTableCard(store: _records);
            },
          ),

          // ---- 注意事项 ----
          const SizedBox(height: 16),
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
                ...[
                  'R4-7 广播不含 SN，按蓝牙名称识别设备（默认 WeCom Note）',
                  '传输完成即判定成功，连接由设备自行断开（无版本比对）',
                  '升级期间保持 App 前台，请勿息屏',
                  '每台结果自动写入「数据记录」表（R4-7 独立，可导出 CSV）',
                ].map((tip) => Padding(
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
                    )),
              ],
            ),
          ),
        ],
      ),
      // 底部固定操作栏
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            border: Border(top: BorderSide(color: cs.outlineVariant)),
          ),
          child: FilledButton.icon(
            icon: const Icon(Icons.play_arrow),
            label: Text('开始批量升级（$found 台）'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              textStyle:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            onPressed: found > 0 ? _beginOta : null,
          ),
        ),
      ),
    );
  }

  void _showHelp(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('使用说明'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('• 选择与设备匹配的 .bin 固件文件（所有设备共用一份）。'),
              SizedBox(height: 6),
              Text('• 输入蓝牙设备名称（默认 WeCom Note），点「开始扫描」。'),
              SizedBox(height: 6),
              Text('• 每轮扫描 10 秒，发现同名设备自动按 MAC 去重累计；收满上限自动停止。'),
              SizedBox(height: 6),
              Text('• 点「开始批量升级」后逐台按 MAC 直连 OTA，传输完成即成功。'),
              SizedBox(height: 6),
              Text('• 每台结束语音播报「成功/失败」，最后一台再播「全部OTA结束」。'),
              SizedBox(height: 6),
              Text('• 结果写入 R4-7 独立的数据记录表，可导出 CSV。'),
              SizedBox(height: 8),
              Text('限制：'),
              Text('• R4-7 广播不含 SN，不做版本比对；'),
              Text('• 同一时刻只能处理一台设备（BLE 限制）。'),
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

/// R4-7 扫描上限默认值（独立于 A4 的 kMaxDeviceCount，方便以后单独调）。
const int kDefaultScanMaxCount = 5;
