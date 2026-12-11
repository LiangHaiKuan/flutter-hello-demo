import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config.dart';
import '../core/debug_gesture.dart';
import '../core/logger.dart';
import '../data/api_client.dart';
import '../data/record_store.dart';
import '../scan_input/scan_input.dart';
import '../services/test_runner.dart';
import '../widgets/audio_player_dialog.dart';
import '../widgets/record_table.dart';
import '../widgets/section_card.dart';

class C3TestPage extends StatefulWidget {
  const C3TestPage({super.key, required this.api});

  final ApiClient api;

  @override
  State<C3TestPage> createState() => _C3TestPageState();
}

class _C3TestPageState extends State<C3TestPage> {
  final TextEditingController _sn = TextEditingController();
  final TextEditingController _rssi = TextEditingController(text: '20');
  final TextEditingController _playMs = TextEditingController(text: '2000');
  final TextEditingController _wait = TextEditingController(text: '10');
  final TextEditingController _audioThreshold = TextEditingController(text: '0.15');
  final TextEditingController _preDelay = TextEditingController(text: '1');

  late List<TestStepState> _steps;
  bool _running = false;
  bool? _passed;
  File? _audioFile;
  int _recordPage = 0;

  @override
  void initState() {
    super.initState();
    _steps = List.generate(TestRunner.stepNames.length, (i) => TestStepState(TestRunner.stepNames[i]));
    RecordStore.instance.addListener(_onStoreChanged);
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _rssi.text = _normalizeRssiText(prefs.getString('c3_rssi'));
      _playMs.text = prefs.getString('c3_play_ms') ?? '2000';
      _wait.text = prefs.getString('c3_wait') ?? '10';
      _audioThreshold.text = prefs.getString('c3_audio_threshold') ?? '0.15';
      _preDelay.text = prefs.getString('c3_pre_delay') ?? '1';
    });
  }

  /// 4g_rssi 是模组换算好的档位（0~31，31 最强），阈值直接填档位，默认 20。
  /// 老版本存的是 dBm 负值（如 -60），语义已变，读到负数或越界一律回落到 20。
  String _normalizeRssiText(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '20';
    final v = int.tryParse(raw.trim());
    if (v == null || v <= 0 || v > 31) return '20';
    return '$v';
  }

  Future<void> _saveConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('c3_rssi', _rssi.text);
    await prefs.setString('c3_play_ms', _playMs.text);
    await prefs.setString('c3_wait', _wait.text);
    await prefs.setString('c3_audio_threshold', _audioThreshold.text);
    await prefs.setString('c3_pre_delay', _preDelay.text);
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    RecordStore.instance.removeListener(_onStoreChanged);
    _sn.dispose();
    _rssi.dispose();
    _playMs.dispose();
    _wait.dispose();
    _audioThreshold.dispose();
    _preDelay.dispose();
    super.dispose();
  }

  TestConfig _config() => TestConfig(
        rssiThreshold: (int.tryParse(_rssi.text.trim()) ?? 20).clamp(0, 31).toInt(),
        playDurationMs: (int.tryParse(_playMs.text) ?? 2000).clamp(100, 60000).toInt(),
        waitSeconds: (int.tryParse(_wait.text) ?? 10).clamp(1, 300).toInt(),
        audioThreshold: (double.tryParse(_audioThreshold.text) ?? 0.15).clamp(0.0, 1.0).toDouble(),
        preRecordDelaySeconds: (int.tryParse(_preDelay.text.trim()) ?? 1).clamp(0, 120).toInt(),
      );

  Future<void> _scan() async {
    final codes = await ScanInput.open(context);
    if (codes == null || codes.isEmpty || !mounted) return;
    setState(() => _sn.text = codes.first.trim());
  }

  Future<void> _start() async {
    final sn = _sn.text.trim();
    if (sn.isEmpty) {
      AppLogger.instance.error('请先输入或扫描 SM 码');
      return;
    }
    await _saveConfig();
    final enabled = _steps.map((e) => e.enabled).toList();
    setState(() {
      _running = true;
      _passed = null;
      _audioFile = null;
      _steps = List.generate(TestRunner.stepNames.length, (i) => TestStepState(TestRunner.stepNames[i], enabled: enabled[i]));
    });
    try {
      final runner = TestRunner(
        api: widget.api,
        config: _config(),
        onStep: (index, state) {
          if (mounted) setState(() => _steps[index] = state);
        },
        onLog: AppLogger.instance.info,
      );
      final result = await runner.run(sn: sn, enabled: enabled);
      if (!mounted) return;
      setState(() {
        _passed = result.passed;
        _audioFile = result.audioFile;
      });
      if (result.passed) _sn.clear();
    } catch (e) {
      AppLogger.instance.error('测试流程异常：$e');
      if (mounted) setState(() => _passed = false);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _playAudio() async {
    final file = _audioFile;
    if (file == null || !await file.exists()) return;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => AudioPlayerDialog(file: file),
    );
  }

  Color _statusColor(StepStatus status) {
    switch (status) {
      case StepStatus.pass:
        return Colors.green;
      case StepStatus.fail:
        return Colors.red;
      case StepStatus.running:
        return Colors.orange;
      case StepStatus.skipped:
        return Colors.grey;
      case StepStatus.pending:
        return Colors.blueGrey;
    }
  }

  String _statusText(StepStatus status) {
    switch (status) {
      case StepStatus.pass:
        return '通过';
      case StepStatus.fail:
        return '失败';
      case StepStatus.running:
        return '执行中';
      case StepStatus.skipped:
        return '跳过';
      case StepStatus.pending:
        return '等待';
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        SectionCard(
          title: 'SN码容器',
          child: Column(
            children: [
              DebugZone(
                name: 'SM码输入框',
                parent: 'SN码容器',
                child: TextField(
                  controller: _sn,
                  enabled: !_running,
                  decoration: const InputDecoration(
                    labelText: 'SM码',
                    hintText: '手输或扫码，例如 ZEEKR20260101800008',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (_) => _start(),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.clear),
                      label: const Text('清空'),
                      onPressed: _running ? null : () => _sn.clear(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('扫码输入'),
                      onPressed: _running ? null : _scan,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                icon: Icon(_running ? Icons.hourglass_bottom : Icons.play_arrow),
                label: Text(_running ? '测试中…' : '开始测试'),
                style: FilledButton.styleFrom(minimumSize: const Size(double.infinity, 44)),
                onPressed: _running ? null : _start,
              ),
            ],
          ),
        ),
        SectionCard(
          title: '过程容器',
          child: Column(
            children: [
              Table(
                border: TableBorder.all(color: Colors.grey.shade300),
                columnWidths: const <int, TableColumnWidth>{
                  0: FixedColumnWidth(42),
                  1: FixedColumnWidth(132),
                  2: FlexColumnWidth(),
                  3: FixedColumnWidth(92),
                },
                children: [
                  const TableRow(
                    decoration: BoxDecoration(color: Color(0xFFE8EEF7)),
                    children: [
                      Text('启用', style: TextStyle(fontWeight: FontWeight.bold)),
                      Text('项目', style: TextStyle(fontWeight: FontWeight.bold)),
                      Text('进度 / 关键信息', style: TextStyle(fontWeight: FontWeight.bold)),
                      Text('结果', style: TextStyle(fontWeight: FontWeight.bold)),
                    ],
                  ),
                  for (var i = 0; i < _steps.length; i++)
                    TableRow(
                      children: [
                        Checkbox(
                          value: _steps[i].enabled,
                          onChanged: _running
                              ? null
                              : (v) => setState(() => _steps[i].enabled = v ?? true),
                        ),
                        Text(_steps[i].name, style: const TextStyle(fontSize: 12)),
                        Text(
                          _steps[i].countdown != null
                              ? '${_steps[i].detail} ${_steps[i].countdown}s'
                              : _steps[i].detail,
                          style: const TextStyle(fontSize: 12),
                        ),
                        InkWell(
                          onTap: i == TestRunner.audioStepIndex && _steps[i].status == StepStatus.pass
                              ? _playAudio
                              : null,
                          child: Text(
                            _statusText(_steps[i].status),
                            style: TextStyle(
                              color: _statusColor(_steps[i].status),
                              fontWeight: FontWeight.bold,
                              decoration:
                                  i == TestRunner.audioStepIndex && _steps[i].status == StepStatus.pass
                                      ? TextDecoration.underline
                                      : null,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 10),
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 22),
                decoration: BoxDecoration(
                  color: _passed == null
                      ? Colors.blueGrey.shade100
                      : _passed!
                          ? Colors.green.shade100
                          : Colors.red.shade100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _passed == null ? '等待测试' : _passed! ? 'PASS  测试通过' : 'FAIL  测试失败',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.bold,
                    color: _passed == null
                        ? Colors.blueGrey
                        : _passed!
                            ? Colors.green.shade900
                            : Colors.red.shade900,
                  ),
                ),
              ),
            ],
          ),
        ),
        SectionCard(
          title: '配置容器',
          child: Column(
            children: [
              _numberField(_rssi, '4G信号强度阈值（0~31，默认20，≥阈值算合格）'),
              const SizedBox(height: 8),
              _numberField(_playMs, '播放时长（毫秒，固定1000Hz）'),
              const SizedBox(height: 8),
              _numberField(_wait, '录音回传等待时间（秒）'),
              const SizedBox(height: 8),
              _numberField(_audioThreshold, '自动音频分析阈值（0~1，默认0.15）'),
              const SizedBox(height: 8),
              _numberField(_preDelay, '下发开始录音前的延时（秒，默认1）'),
            ],
          ),
        ),
        SectionCard(
          title: '记录容器',
          child: Column(
            children: [
              RecordTable(rows: RecordStore.instance.testRecordsTable(page: _recordPage)),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: '上一页',
                    onPressed: _recordPage > 0 ? () => setState(() => _recordPage--) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('第 ${_recordPage + 1} 页 / ${(RecordStore.instance.testRecords.length / 10).ceil().clamp(1, 9999)} 页'),
                  IconButton(
                    tooltip: '下一页',
                    onPressed: (_recordPage + 1) * 10 < RecordStore.instance.testRecords.length
                        ? () => setState(() => _recordPage++)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: RecordStore.instance.testRecords.isEmpty ? null : RecordStore.instance.deleteLatestTestRecord,
                    child: const Text('删除最新一行'),
                  ),
                  OutlinedButton(
                    onPressed: RecordStore.instance.testRecords.isEmpty ? null : RecordStore.instance.clearTestRecords,
                    child: const Text('删除全部数据'),
                  ),
                  FilledButton.icon(
                    icon: const Icon(Icons.file_download),
                    label: const Text('导出CSV'),
                    onPressed: RecordStore.instance.testRecords.isEmpty ? null : RecordStore.instance.exportTestCsv,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SectionCard(
          title: '注意事项',
          child: Text(
            '1. 测试过程中请保持设备在线，并将手机扬声器靠近设备麦克风。\n'
            '2. 播放 1kHz 声音时请保持环境安静。\n'
            '3. 未勾选的测试项不参与 PASS/FAIL 判定。\n'
            '4. 长按页面任意容器可输出定位信息到调试日志。',
            style: TextStyle(fontSize: 13, height: 1.6),
          ),
        ),
      ],
    );
  }

  Widget _numberField(TextEditingController controller, String label, {bool signed = false}) {
    return TextField(
      controller: controller,
      // signed=true 时用带符号的数字键盘，否则很多输入法打不出负号。
      keyboardType: signed
          ? const TextInputType.numberWithOptions(signed: true)
          : TextInputType.number,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    );
  }
}
