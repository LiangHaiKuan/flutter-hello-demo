import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../ble/ble_permissions.dart';
import '../ble/t11_naming.dart';
import '../config/app_constants.dart';
import '../config/ota_config.dart';
import '../data/code_list_store.dart';
import '../data/record_store.dart';
import '../queue/ota_queue_controller.dart';
import '../series/product_series.dart';
import '../util/voice_announcer.dart';
import 'admin_dialogs.dart';
import 'camera_scan_page.dart';
import 'config_card.dart';
import 'firmware_card.dart';
import 'firmware_picker.dart';
import 'queue_progress_page.dart';
import 'record_table_card.dart';

/// 扫码识别结果：把多行文本解析成「按顺序升级的 SM 码列表」。
class SnScanResult {
  const SnScanResult({
    required this.accepted,
    required this.validAll,
    required this.duplicates,
  });

  /// 实际参与升级的 SM 码（去重后按输入顺序取前 maxCount 个）。
  final List<String> accepted;

  /// 全部合法 SM 码（去重、未按上限截断）。
  final List<String> validAll;

  /// 因重复被跳过的 SM 码。
  final List<String> duplicates;

  /// 超出上限、被丢弃的台数。
  int get overflow => validAll.length - accepted.length;

  /// 去重后的总数（可能大于上限）。
  int get total => validAll.length;
}

/// 解析扫码枪输入的多行文本 → SM 码列表。
///
/// 规则（按产线扫码习惯设计，**不限定格式**——各系列 SM 码规则不同，
/// 可能是纯数字也可能带字母，格式校验交给各系列自己的广播匹配逻辑）：
/// - 一行一个 SM 码，扫码枪自带回车，扫完自动换行；
/// - 换行 / 制表 / 空格都算分隔符（有的枪后缀配的是 Tab，一并兼容）；
/// - 非空行就是一个码，去重且保持输入顺序；
/// - 超过 [maxCount] 的部分直接丢弃（只升级前 [maxCount] 台）。
SnScanResult parseScannedSns(String raw, int maxCount) {
  final lines =
      raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final duplicates = <String>[];
  final seen = <String>{};
  final validAll = <String>[];

  for (final line in lines) {
    // 一行里若出现多个空白分隔的片段（Tab 后缀的枪），逐个当候选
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
  return SnScanResult(
    accepted: accepted,
    validAll: validAll,
    duplicates: duplicates,
  );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.series});

  /// 当前产品系列（由系列选择页传入，决定标题与数据记录存储）。
  final ProductSeries series;

  @override
  State<HomePage> createState() => _HomePageState();
}

/// SM 码扫码输入工作页（按 SN 广播匹配的系列，如 A4）。
/// 与其它系列的差异只在「怎么找到设备」；OTA 流程由 OtaRunner 统一实现。
class _HomePageState extends State<HomePage> {
  /// SN 多行输入框：扫码枪一行扫一台，枪自带回车自动换行。
  final TextEditingController _snCtl = TextEditingController();

  final OtaQueueController _queue = OtaQueueController();

  /// 当前生效的设备数量上限。默认 [kMaxDeviceCount]，调整需二次确认（见 [_adjustMaxCount]）。
  int _maxDeviceCount = kMaxDeviceCount;

  ByteData? _firmware;
  String? _firmwareName;
  int? _firmwareSize;

  /// 产线数据记录仓库（按系列隔离存储，自动持久化，重启后自动恢复）。
  late final RecordStore _records = RecordStore(seriesId: widget.series.id);

  /// 产线升级配置（按系列隔离持久化：A4 用 config.json，其它系列各自文件）。
  ///
  /// 版本查询方式的默认值随系列走：自营系列默认勾选 0x93，C3 默认用 0x17。
  late final OtaConfig _config = OtaConfig(
    seriesId: widget.series.id,
    seriesDefaults: <String, Object>{
      if (widget.series.supportsInfo93Switch)
        OtaConfig.kUseInfo93: widget.series.defaultUseInfo93,
    },
  );

  /// 黑白名单仓库（按系列隔离持久化；默认都不启用，不做任何拦截）。
  late final CodeListStore _codeLists = CodeListStore(seriesId: widget.series.id);

  /// 相机扫码配置（按系列隔离持久化；自动扫描 / 间隔 / 前缀后缀处理等）。
  late final ScanInputStore _scanInput =
      ScanInputStore(seriesId: widget.series.id);

  @override
  void initState() {
    super.initState();
    // 恢复上次运行的数据表（首次运行无事发生）
    _records.load();
    // 恢复上次的升级配置（首次运行用默认值：版本对比=开、语音播报=开）
    _config.load();
    // 恢复本系列上次的黑白名单（A 系列的名单不会影响 B 系列）
    _codeLists.load();
    // 恢复本系列上次的相机扫码配置
    _scanInput.load();
  }

  @override
  void dispose() {
    _snCtl.dispose();
    _queue.dispose();
    _records.dispose();
    _config.dispose();
    _codeLists.dispose();
    _scanInput.dispose();
    super.dispose();
  }

  /// 当前输入框内容实时解析出的扫码结果（按当前上限裁剪）。
  SnScanResult get _scan => parseScannedSns(_snCtl.text, _maxDeviceCount);

  /// 识别预览：把「将要升级的 SM 码」按顺序列出来，开工前核对一眼。
  Future<void> _previewScan() async {
    final scan = _scan;
    if (scan.accepted.isEmpty && scan.duplicates.isEmpty) {
      _toast('请先扫码输入 SM 码（一行一台）');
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
                      '只升级前 $_maxDeviceCount 台，后 ${scan.overflow} 台丢弃。',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: Colors.orange),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (scan.accepted.isEmpty)
                    const Text('没有可升级的 SN')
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

  /// 一键清空扫码输入框。
  void _clearSnInput() {
    _snCtl.clear();
    setState(() {});
  }

  /// 打开相机扫码输入页。
  /// 返回的 SM 码逐行追加到扫码输入框（一行一条，与扫码枪输入混用无冲突，
  /// 重复的码由 parseScannedSns 统一去重）。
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
    _toast('📷 已推送 ${codes.length} 个 SM 码到扫码输入框');
  }


  /// 调整设备数量上限。先「二次确认」，确认后输入新的上限值并生效。
  Future<void> _adjustMaxCount() async {
    // 1. 二次确认（无密码）
    final ok = await showRcConfirm(
      context,
      title: '调整设备数量上限',
      content: '当前上限：$_maxDeviceCount 台。\n确定要调整吗？',
    );
    if (!ok || !mounted) return;

    // 2. 输入新上限
    if (!mounted) return;
    final newMax = await showMaxCountDialog(context, currentMax: _maxDeviceCount);
    if (newMax != null && newMax != _maxDeviceCount && mounted) {
      setState(() => _maxDeviceCount = newMax);
      _toast('上限已调整为 $newMax 台');
    }
  }

  Future<void> _pickFirmware() async {
    // 所有系列共用：选 .bin → 回到 App 弹「二次确认」（选错固件会刷坏设备）
    final picked = await pickFirmwareWithConfirm(context);
    if (picked == null || !mounted) return;
    setState(() {
      _firmware = picked.data;
      _firmwareName = picked.name;
      _firmwareSize = picked.size;
    });
    _queue.setFirmware(picked.data);
  }

  Future<void> _startQueue() async {
    if (!widget.series.filterReady) {
      _toast('${widget.series.displayName} 的广播包过滤还没适配，暂不能开始升级');
      return;
    }
    final scan = _scan;
    if (scan.accepted.isEmpty) {
      _toast('请扫码输入至少一个 SM 码（一行一台）');
      return;
    }
    if (_firmware == null) {
      _toast('请先选择固件 .bin 文件');
      return;
    }

    // 超过上限：明确告知会丢弃哪些台，确认后再开工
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
            '本次只升级前 $_maxDeviceCount 台（按扫码顺序），'
            '后 ${scan.overflow} 台会被丢弃。\n\n是否继续？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('继续升级'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    // 权限检查
    final err = await BlePermissions.ensureAllGranted();
    if (err != null) {
      _toast(err);
      return;
    }

    // ---- 名称匹配系列（T11 / C3）：把输入归一化成连接目标 ----
    // T11：同一台设备可输入 InnAIO-35E6A6 / C2010B35E6A6 / 35E6A6，
    //      统一提取尾号：连接蓝牙名 = InnAIO-尾号，记录 = SM前缀 + 尾号。
    // C3：SM码本身就是蓝牙名（如 ZEEKR20260101800009），原样直接连接，
    //     记录 / 黑白名单也用原码，不做任何拆解。
    final isNamePrefix =
        widget.series.connectMode == SeriesConnectMode.bleNamePrefix;
    final isNameExact =
        widget.series.connectMode == SeriesConnectMode.bleNameExact;
    final smPrefix = _config.smPrefix.trim();
    if (isNamePrefix || isNameExact) {
      final targets = <({String bleName, String smCode})>[];
      final seenTails = <String>{};
      for (final token in scan.accepted) {
        if (isNamePrefix) {
          final tail = T11Naming.extractTail(token, smPrefix);
          if (tail == null) {
            _toast('识别不了这一行：「$token」（去掉前缀后没有尾号）');
            return;
          }
          if (!seenTails.add(tail)) continue; // 同一台的三种写法只保留第一个
          targets.add((
            bleName: T11Naming.bleName(tail),
            smCode: T11Naming.fullSm(tail, smPrefix),
          ));
        } else {
          // C3 工牌：蓝牙名 = SM码原样，去重后直接作为连接目标
          final name = token.trim();
          if (name.isEmpty) {
            _toast('有一行是空的，检查一下输入');
            return;
          }
          if (!seenTails.add(name)) continue; // 重复码只保留第一个
          targets.add((bleName: name, smCode: name));
        }
      }
      if (targets.isEmpty) {
        _toast('归一化后没有可升级的设备');
        return;
      }
      _queue.setNamePrefixTargets(targets);

      // 黑白名单按完整 SM 码检查；任务行展示连接名，所以拦截表按蓝牙名做键
      final blocked = <String, String>{};
      for (final t in targets) {
        final reason = _codeLists.blockReasonFor(t.smCode);
        if (reason != null) blocked[t.bleName] = reason;
      }
      if (blocked.isNotEmpty) _queue.markBlocked(blocked);
      if (blocked.isNotEmpty) {
        final blockedNames = blocked.keys.take(5).join('、');
        final more = blocked.length > 5 ? ' 等${blocked.length}台' : '';
        _toast('🚫 已拦截 ${blocked.length} 台：$blockedNames$more（见进度列表原因）');
      }
    } else {
      _queue.setTargets(scan.accepted);

      // ---- 黑名单 / 白名单拦截 ----
      // 未启用时 blockReasonFor 恒返回 null（用户想扫什么就扫什么）。
      // 被拦的台不进入升级流程，在进度列表里标橙色「已拦截」+ 原因。
      final blocked = <String, String>{};
      for (final sn in scan.accepted) {
        final reason = _codeLists.blockReasonFor(sn);
        if (reason != null) blocked[sn] = reason;
      }
      if (blocked.isNotEmpty) {
        _queue.markBlocked(blocked);
        final blockedSns = blocked.keys.take(5).join('、');
        final more = blocked.length > 5 ? ' 等${blocked.length}台' : '';
        _toast('🚫 已拦截 ${blocked.length} 台：$blockedSns$more（见进度列表原因）');
      }
    }

    // 数据记录：本轮点一次开始 = 一张新表；每台结束（成功/失败）写一行。
    _records.beginRound(_firmwareName ?? '');

    // 运行时配置快照：本次队列按「点开始那一刻」的设置执行
    _queue.compareVersion = _config.compareVersion;
    _queue.testMode = _config.testMode;
    _queue.motorFeedback = widget.series.motorFeedback;
    _queue.useInfo93 = _config.useInfo93;

    _queue.onDeviceFinished = (task, result) =>
        _records.addFromResult(task.recordId ?? task.sn, result);

    // 语音播报：每台结束播「成功」/「失败」；最后一台播完再补「全部OTA结束」。
    // 播报在 VoiceAnnouncer 内部串行排队，不影响升级节奏。
    _queue.onDeviceDone = (success, isLast) {
      if (!_config.voiceEnabled) return;
      VoiceAnnouncer.instance.announce(success ? '成功' : '失败');
      if (isLast) {
        // 排在「成功/失败」之后播；时长至少 3 秒，确保 > 2 秒能被听见
        VoiceAnnouncer.instance.announce(
          '全部OTA结束',
          minDuration: const Duration(seconds: 3),
        );
      }
    };
    if (_config.voiceEnabled) {
      // 预热 TTS 引擎，避免最后一台播报时才初始化（会晚半秒）
      VoiceAnnouncer.instance.warmUp();
    }

    if (!mounted) return;
    // 跳到进度页，并在那里启动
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final tips = <String>[
      '所有设备须处于开机状态且电量充足',
      '固件须与 ${widget.series.displayName} 设备型号一致',
      '所有设备须在蓝牙范围内（约 5m 内）',
      '升级期间保持 App 前台，请勿息屏',
      if (!widget.series.filterReady)
        '② 为占坑：本系列广播包过滤尚未适配，暂不能开始升级',
      '「前后版本对比」开启时，版本变化才算成功（可在 ④ 升级配置中关闭）',
      '「纯测试模式」只确认 bin 完整下发，不验证是否真的刷成功（正式生产勿开）',
      // ---- 版本查询指令说明（自营SN码系列 / C3工牌）----
      if (widget.series.supportsInfo93Switch &&
          widget.series.defaultUseInfo93) ...[
        '版本查询指令：默认 0x93（错位指令）—— 回复内容多（MAC / SN / 电量 / TF / '
            '版本等）；这条指令本身是错位的，但产线目前仍在大量使用，协议不动',
        '不需要这些额外内容时，可在 ④ 取消勾选「使用错位 0x93 指令」，'
            '改用正确的 FF 55 AA 00 17 只查版本号',
        '改用 FF 55 AA 00 17 后只能拿到版本号，记录表中 MAC / 电量 / TF 等列留空，'
            '不会填假数据（有什么记什么，没有就空）',
      ],
      if (widget.series.supportsInfo93Switch &&
          !widget.series.defaultUseInfo93) ...[
        '版本查询指令（C3 正确指令）：下发 FF 55 AA 00 17，设备回复一段文本，'
            '形如 "2025/01/01-12:00:00 v2.0.6"；升级前后版本都用这条指令查询与比对',
        '回复里的日期 2025/01/01-12:00:00 是固件里写死的字符、永远不变，'
            '不能当版本判据；只用正则取 vX.Y.Z 作为版本号',
        'C3 以后不再移植 0x93 错位指令，因此拿不到 MAC / SN / 电量 / TF 等信息，'
            '记录表这些列留空；若个别固件仍带 0x93，可在 ④ 勾选「使用错位 0x93 指令」获取',
      ],
      if (widget.series.motorFeedback == MotorFeedbackMode.legacyEcho)
        '马达震动指令是错的：下发 FF 55 AA 02 90 01 00，设备回传同一串 —— '
            '这条是产测协议一直延续下来的错误指令；通信协议保持不动，错将错就错'
            '（设备能原样回包即判成功）',
      if (widget.series.motorFeedback == MotorFeedbackMode.c3VibrateAck)
        '马达震动指令（正确指令）：下发 FF 55 AA 01 90 01，设备开始持续震动，'
            '随后回复 FF 55 AA 01 90 00 FF 55 AA 00 2F；收到该回包即判定本台成功',
      '成功设备马达会持续震动（不震动的单台单独处理）',
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.series.pageTitle ??
            '${widget.series.displayName}批量OTA升级工具'),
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

          // ---- ② SM 码输入（扫码枪多行输入）----
          // 广播过滤未适配的系列（R4-5 / T11 / T15）在这里显示占坑提示，
          // 其它容器（固件/记录/配置/注意事项）照常可用。
          if (widget.series.filterReady)
            _SnInputCard(
              controller: _snCtl,
              maxCount: _maxDeviceCount,
              isCustomMax: _maxDeviceCount != kMaxDeviceCount,
              onPreview: _previewScan,
              onAdjustMax: _adjustMaxCount,
              onClear: _clearSnInput,
              onCameraScan: _openCameraScan,
              hintExample: widget.series.connectMode ==
                      SeriesConnectMode.bleNamePrefix
                  ? '一行一台，下面三种写法指同一台设备：\n'
                      'InnAIO-35E6A6\n'
                      'C2010B35E6A6\n'
                      '35E6A6'
                  : null,
            )
          else
            _SnPlaceholderCard(seriesName: widget.series.displayName),
          const SizedBox(height: 16),

          // ---- ③ 数据记录（无记录时整体隐藏）----
          AnimatedBuilder(
            animation: _records,
            builder: (context, _) {
              if (_records.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: RecordTableCard(store: _records, indexLabel: '③'),
              );
            },
          ),

          // ---- ④ 升级配置（复选框等；后续新增配置项往 config_card.dart 里加）----
          AnimatedBuilder(
            animation: _config,
            builder: (context, _) => Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: ConfigCard(
                config: _config,
                codeLists: _codeLists,
                indexLabel: '④',
                series: widget.series,
              ),
            ),
          ),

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
                    Text('⑤ 注意事项',
                        style: theme.textTheme.labelLarge
                            ?.copyWith(color: cs.onErrorContainer)),
                  ],
                ),
                const SizedBox(height: 8),
                ...tips.map((tip) => Padding(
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
          // 只监听扫码输入变化，击键时仅重建这个按钮，不动整个页面
          child: AnimatedBuilder(
            animation: _snCtl,
            builder: (context, _) {
              if (!widget.series.filterReady) {
                // 广播过滤未适配：界面能用，但不允许开始（否则每台都扫描超时）
                return FilledButton.icon(
                  icon: const Icon(Icons.construction),
                  label: Text('${widget.series.displayName} 广播过滤待适配'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    textStyle: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  onPressed: null,
                );
              }
              final validCount = _scan.accepted.length;
              final canStart = validCount > 0 && _firmware != null;
              return FilledButton.icon(
                icon: const Icon(Icons.play_arrow),
                label: Text(canStart
                    ? '开始批量升级（$validCount 台）'
                    : '开始批量升级'),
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
              _HelpItem('1', '① 选择与设备型号匹配的 .bin 固件文件；选完会弹「确认固件」，看清文件名再点确认。'),
              _HelpItem('2', '② 用扫码枪连续扫设备 SM 码：一行扫一台，扫完自动换行，不用点任何按钮。'),
              _HelpItem('3', '点「识别预览」可核对识别到几台、顺序对不对；超过上限的会自动丢弃。'),
              _HelpItem('4', '③ 数据记录：每台结果自动写入，可导出 CSV（第 1 行第 3 列是固件文件名）。'),
              _HelpItem('5', '④ 升级配置：前后版本对比 / 结果语音播报 / 纯测试模式（仅测试用）。'),
              _HelpItem('6', '点「开始批量升级」后逐台执行：扫描 → 连接 → 查版本 → OTA → 等重启 → 回连 → 再查版本 → 比对通过 → 下发震动。'),
              _HelpItem('7', '「纯测试模式」只确认 bin 完整下发，不等重启、不回连、不比对、不发震动（正式生产勿开）。'),
              _HelpItem('8', '单台失败不会中断队列，会自动跳到下一台；最后一台播完再播「全部OTA结束」。'),
              SizedBox(height: 8),
              Text('限制：'),
              Text('• 每个系列只能处理自己那一类设备（自营SN码系列按广播 SN、T11 按蓝牙名称 InnAIO-尾号、C3工牌 SM码即蓝牙名原样连接）；'),
              Text('• 同一时刻只能处理一台设备（BLE 限制）；'),
              Text('• 开启版本对比时，前后一致视为升级未生效（失败）；'),
              Text('• 不做降级保护（固件版本低于设备当前版本时设备端会拒绝）；'),
              Text('• iOS 切后台会暂停蓝牙，需保持前台。'),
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

// 固件选择卡片已抽取到 lib/ui/firmware_card.dart（FirmwareCard，各系列共用）

// -------------------- SN 输入卡片（扫码枪多行输入）--------------------

class _SnInputCard extends StatelessWidget {
  const _SnInputCard({
    required this.controller,
    required this.maxCount,
    required this.isCustomMax,
    required this.onPreview,
    required this.onAdjustMax,
    required this.onClear,
    required this.onCameraScan,
    this.hintExample,
  });

  /// 输入框示例文案（各系列不同；为空用默认示例）。
  final String? hintExample;

  /// 多行 SN 输入框（扫码枪一行扫一台，枪自带回车自动换行）。
  final TextEditingController controller;

  /// 当前设备数量上限：超出的 SN 直接丢弃。
  final int maxCount;
  final bool isCustomMax;
  final VoidCallback onPreview;
  final VoidCallback onAdjustMax;
  final VoidCallback onClear;

  /// 打开相机扫码输入页（跳转由 HomePage 实现）。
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
        // 击键时只重建这张卡片，不影响页面其它部分
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            final scan = parseScannedSns(controller.text, maxCount);
            final overflow = scan.overflow;
            final hasText = controller.text.trim().isNotEmpty;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.qr_code_scanner, size: 20, color: cs.primary),
                    const SizedBox(width: 8),
                    Text('② 扫码输入设备 SM 码',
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
                  '按扫码顺序取前 $maxCount 台升级，多出的自动丢弃',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: controller,
                  minLines: 6,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  // 不限制字符内容：各系列 SM 码规则不同（可能带字母），
                  // 格式是否正确由各系列的广播匹配逻辑把关
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 15,
                    height: 1.6,
                    letterSpacing: 1,
                  ),
                  decoration: InputDecoration(
                    hintText: hintExample == null
                        ? '在这里连续扫码，一行一台\n\n'
                            '一行一个 SM 码（数字/字母均可），例如：\n'
                            '8691234567890123\n'
                            'A4X-2026-0001'
                        : '在这里连续扫码，一行一台\n\n$hintExample',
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
                const SizedBox(height: 4),

                // 超上限：明确告知丢几台
                if (overflow > 0)
                  _SnHint(
                    color: Colors.orange,
                    icon: Icons.warning_amber_rounded,
                    text: '共扫到 ${scan.total} 台，超过上限 $maxCount 台：'
                        '只升级前 $maxCount 台，后 $overflow 台将被丢弃',
                  ),
                if (scan.duplicates.isNotEmpty)
                  _SnHint(
                    color: Colors.orange,
                    icon: Icons.content_copy,
                    text: '有 ${scan.duplicates.length} 个 SM 码重复扫码，已自动去重',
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
                    // 相机扫码输入（紧跟「识别预览」右边）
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
                      label:
                          Text(isCustomMax ? '上限 $maxCount（已改）' : '调整上限'),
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

/// 卡片内的一行状态提示（图标 + 文字，可换行）。
class _SnHint extends StatelessWidget {
  const _SnHint({
    required this.color,
    required this.icon,
    required this.text,
  });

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

/// ② 占坑卡片：该系列的广播包过滤尚未适配（界面照常可用，只是不能扫码升级）。
class _SnPlaceholderCard extends StatelessWidget {
  const _SnPlaceholderCard({required this.seriesName});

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
                Text('② 扫码输入设备 SM 码',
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
                      Text(
                        '占坑使用',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: warn,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '$seriesName 的蓝牙广播包格式还没适配，这里暂时不能扫码升级。\n'
                    '其它容器（固件选择 / 数据记录 / 升级配置）可以正常使用；'
                    '适配完成后此处会自动变成扫码输入框。',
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

class _HelpItem extends StatelessWidget {
  const _HelpItem(this.num, this.text);
  final String num;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 10,
            backgroundColor: Theme.of(context).colorScheme.primaryContainer,
            child: Text(num,
                style: const TextStyle(fontSize: 11),
                textAlign: TextAlign.center),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}

