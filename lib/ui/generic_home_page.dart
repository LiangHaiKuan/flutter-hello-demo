import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../ble/ble_permissions.dart';
import '../ble/generic_scanner.dart';
import '../config/ota_config.dart';
import '../data/record_store.dart';
import '../queue/ota_queue_controller.dart';
import '../series/product_series.dart';
import '../util/voice_announcer.dart';
import 'admin_dialogs.dart';
import 'firmware_card.dart';
import 'firmware_picker.dart';
import 'generic_config_card.dart';
import 'queue_progress_page.dart';
import 'record_table_card.dart';

/// ═════════════════════════════════════════════════════════════════
/// 通用系列工作页（没有 SM 码，靠扫描列表勾选设备）。
///
/// 容器顺序：
///   ① 选择固件   ② 数据记录   ③ 升级配置   ④ 蓝牙列表   ⑤ 注意事项
/// 相比 SN 类系列：去掉「扫码输入 SM 码」，多一个「蓝牙列表」。
///
/// 升级方式：按 MAC 直连（扫描时已拿到底层地址），
/// 判定标准：bin 完整下发即成功（不等重启 / 不回连 / 不比对版本）。
/// 数据记录按 MAC 记（系列独立存储，`GENERIC`）。
/// ═════════════════════════════════════════════════════════════════
class GenericHomePage extends StatefulWidget {
  const GenericHomePage({super.key, required this.series});

  final ProductSeries series;

  @override
  State<GenericHomePage> createState() => _GenericHomePageState();
}

class _GenericHomePageState extends State<GenericHomePage> {
  final OtaQueueController _queue = OtaQueueController();
  final OtaConfig _config = OtaConfig(seriesId: 'GENERIC');
  late final RecordStore _records = RecordStore(seriesId: widget.series.id);
  final GenericScanner _scanner = GenericScanner();
  final TextEditingController _nameCtl = TextEditingController();

  ByteData? _firmware;
  String? _firmwareName;
  int? _firmwareSize;

  /// 已勾选的设备（MAC → 快照）。用快照而不是引用列表里的对象，
  /// 设备暂时消失在扫描结果里也不会丢掉用户的选择。
  final Map<String, GenericDevice> _selectedDevices = {};

  /// 正在「测试一下」的设备 MAC（按钮转圈用）。
  final Set<String> _testing = <String>{};

  @override
  void initState() {
    super.initState();
    _records.load();
    _config.load().then((_) {
      if (!mounted) return;
      setState(() => _nameCtl.text = _config.genericName);
      _scanner.setFilter(
        nameContains: _config.genericName,
        rssiFloor: _config.genericMinRssi,
      );
    });
    // 扫描期间保持常亮，避免息屏断蓝牙
    WakelockPlus.enable();
  }

  @override
  void dispose() {
    _scanner.dispose();
    _nameCtl.dispose();
    _queue.dispose();
    _records.dispose();
    _config.dispose();
    WakelockPlus.disable();
    super.dispose();
  }

  // -------------------- 固件 --------------------

  Future<void> _pickFirmware() async {
    final picked = await pickFirmwareWithConfirm(context);
    if (picked == null || !mounted) return;
    setState(() {
      _firmware = picked.data;
      _firmwareName = picked.name;
      _firmwareSize = picked.size;
    });
    _queue.setFirmware(picked.data);
  }

  // -------------------- 扫描 --------------------

  void _onNameChanged(String value) {
    _config.genericName = value;
    _scanner.setFilter(nameContains: value);
  }

  void _onRssiChanged(int value) {
    _config.genericMinRssi = value;
    _scanner.setFilter(rssiFloor: _config.genericMinRssi);
  }

  Future<void> _startScan() async {
    final err = await BlePermissions.ensureAllGranted();
    if (err != null) {
      _toast(err);
      return;
    }
    if (!mounted) return;
    _scanner.setFilter(
      nameContains: _nameCtl.text,
      rssiFloor: _config.genericMinRssi,
    );
    await _scanner.start();
  }

  Future<void> _stopScan() async {
    await _scanner.stop();
  }

  Future<void> _adjustMax() async {
    final ok = await showRcConfirm(
      context,
      title: '调整设备数量上限',
      content: '当前上限：${_config.genericMaxCount} 台。\n确定要调整吗？',
    );
    if (!ok || !mounted) return;

    final newMax = await showMaxCountDialog(
      context,
      currentMax: _config.genericMaxCount,
      minAllowed: _selectedDevices.length,
      minAllowedHint: '不能小于已勾选的 ${_selectedDevices.length} 台',
    );
    if (newMax == null || !mounted) return;
    _config.genericMaxCount = newMax;
    _toast('上限已调整为 $newMax 台');
  }

  // -------------------- 勾选 --------------------

  void _toggleDevice(GenericDevice d, bool checked) {
    if (!checked) {
      setState(() => _selectedDevices.remove(d.mac));
      return;
    }
    final maxCount = _config.genericMaxCount;
    if (_selectedDevices.length >= maxCount) {
      _showLimitDialog(maxCount);
      return;
    }
    setState(() => _selectedDevices[d.mac] = d);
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
          '需要多升几台？先取消勾选几台，'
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

  // -------------------- 测试连接 --------------------

  Future<void> _testDevice(GenericDevice d) async {
    if (_testing.contains(d.mac)) return;
    setState(() => _testing.add(d.mac));
    final err = await _scanner.testConnect(d.mac);
    if (!mounted) return;
    setState(() => _testing.remove(d.mac));
    if (err == null) {
      _toast('已连接「${d.displayName}」并断开，请确认哪台设备有反应');
    } else {
      _toast(err);
    }
  }

  // -------------------- 一键升级 --------------------

  Future<void> _startUpgrade() async {
    if (_selectedDevices.isEmpty) {
      _toast('请先勾选要升级的设备');
      return;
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

    // 扫描会干扰连接，升级前先停掉
    await _scanner.stop();
    if (!mounted) return;

    _queue.setMacDeviceTargets(
      _selectedDevices.values
          .map((d) => (name: d.name, mac: d.mac))
          .toList(growable: false),
    );

    // 数据记录：本轮 = 一张新表（通用系列独立存储）
    _records.beginRound(_firmwareName ?? '');
    _queue.onDeviceFinished = (task, result) =>
        _records.addFromResult(task.recordId ?? task.sn, result);

    // 语音播报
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

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  // -------------------- UI --------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.series.displayName}批量OTA升级工具'),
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
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          // ---- ① 固件选择 ----
          FirmwareCard(
            firmwareName: _firmwareName,
            firmwareSize: _firmwareSize,
            onPick: _pickFirmware,
          ),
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

          // ---- ③ 升级配置 ----
          AnimatedBuilder(
            animation: Listenable.merge([_config, _scanner]),
            builder: (context, _) => Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: GenericConfigCard(
                config: _config,
                nameCtl: _nameCtl,
                scanning: _scanner.scanning,
                foundCount: _scanner.devices.length,
                selectedCount: _selectedDevices.length,
                indexLabel: '③',
                onNameChanged: _onNameChanged,
                onStartScan: _startScan,
                onStopScan: _stopScan,
                onAdjustMax: _adjustMax,
                onRssiChanged: _onRssiChanged,
              ),
            ),
          ),

          // ---- ④ 蓝牙列表（没扫到设备就整块隐藏）----
          AnimatedBuilder(
            animation: _scanner,
            builder: (context, _) {
              final devices = _scanner.devices;
              if (devices.isEmpty && _selectedDevices.isEmpty) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: _DeviceListCard(
                  devices: devices,
                  selected: _selectedDevices,
                  testing: _testing,
                  maxCount: _config.genericMaxCount,
                  canUpgrade: _firmware != null && _selectedDevices.isNotEmpty,
                  onToggle: _toggleDevice,
                  onTest: _testDevice,
                  onUpgrade: _startUpgrade,
                ),
              );
            },
          ),

          // ---- ⑤ 注意事项 ----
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
                    Text('⑤ 注意事项',
                        style: theme.textTheme.labelLarge
                            ?.copyWith(color: cs.onErrorContainer)),
                  ],
                ),
                const SizedBox(height: 8),
                ...[
                  '通用系列不认 SM 码，设备只能靠「蓝牙名称 + 信号强弱」选',
                  '分不清哪台是目标设备时，点「测试一下」——设备会有反应',
                  '判定标准：bin 完整下发即成功（不等重启、不回连、不比对版本）',
                  '勾选台数受「升级配置」里的上限限制，默认 ${_config.genericMaxCount} 台',
                  '升级期间保持 App 前台，请勿息屏；设备须在 5 米内',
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
    );
  }

  void _showHelp() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('使用说明（通用系列）'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('• ① 选择固件 .bin，选完会弹确认框，看清文件名。'),
              SizedBox(height: 6),
              Text('• ③ 升级配置：填蓝牙名称（留空=不过滤）、拖信号强度下限、点「开始搜索」。'),
              SizedBox(height: 6),
              Text('• ④ 蓝牙列表：每台一行，勾选后点「一键升级」；「测试一下」会让设备连上 0.5 秒再断开，靠设备反应认人。'),
              SizedBox(height: 6),
              Text('• 勾选台数受上限限制，超了会弹提示；上限改动需二次确认。'),
              SizedBox(height: 6),
              Text('• ② 数据记录按 MAC 记录：MAC / 结果 / 失败原因 / 耗时 / 时间。'),
              SizedBox(height: 6),
              Text('• 升级判定：bin 完整下发即成功，不做重启回连与版本比对。'),
            ],
          ),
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
}

// -------------------- 蓝牙列表容器 --------------------

class _DeviceListCard extends StatelessWidget {
  const _DeviceListCard({
    required this.devices,
    required this.selected,
    required this.testing,
    required this.maxCount,
    required this.canUpgrade,
    required this.onToggle,
    required this.onTest,
    required this.onUpgrade,
  });

  final List<GenericDevice> devices;
  final Map<String, GenericDevice> selected;
  final Set<String> testing;
  final int maxCount;
  final bool canUpgrade;
  final void Function(GenericDevice device, bool checked) onToggle;
  final Future<void> Function(GenericDevice device) onTest;
  final VoidCallback onUpgrade;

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
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bluetooth, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('④ 蓝牙列表（${devices.length} 台）',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
                FilledButton.icon(
                  onPressed: canUpgrade ? onUpgrade : null,
                  icon: const Icon(Icons.rocket_launch, size: 18),
                  label: Text('一键升级（${selected.length} 台）'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '已勾选 ${selected.length} / 上限 $maxCount 台 · '
              '按信号强弱排序，每 3 秒刷新',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
            ),
            const SizedBox(height: 8),
            for (final d in devices) ...[
              _DeviceRow(
                device: d,
                checked: selected.containsKey(d.mac),
                testing: testing.contains(d.mac),
                onToggle: (v) => onToggle(d, v),
                onTest: () => onTest(d),
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.device,
    required this.checked,
    required this.testing,
    required this.onToggle,
    required this.onTest,
  });

  final GenericDevice device;
  final bool checked;
  final bool testing;
  final ValueChanged<bool> onToggle;
  final VoidCallback onTest;

  Color _rssiColor() {
    if (device.rssi >= -60) return Colors.green.shade700;
    if (device.rssi >= -75) return Colors.orange.shade800;
    return Colors.red.shade700;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: checked
            ? cs.primaryContainer.withValues(alpha: 0.35)
            : cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: checked ? cs.primary.withValues(alpha: 0.6) : cs.outlineVariant,
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          Checkbox(
            value: checked,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: (v) => onToggle(v ?? false),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  device.mac,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(fontFamily: 'monospace', color: cs.outline),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${device.rssi} dBm',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: _rssiColor(),
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              SizedBox(
                height: 26,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: testing ? null : onTest,
                  child: testing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('测试一下', style: TextStyle(fontSize: 12)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
