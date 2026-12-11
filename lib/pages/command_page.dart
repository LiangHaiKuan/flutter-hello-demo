import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/debug_gesture.dart';
import '../core/logger.dart';
import '../data/api_client.dart';
import '../data/models.dart';
import '../data/record_store.dart';
import '../scan_input/scan_input.dart';
import '../widgets/record_table.dart';
import '../widgets/section_card.dart';

class CommandPage extends StatefulWidget {
  const CommandPage({super.key, required this.api});

  final ApiClient api;

  @override
  State<CommandPage> createState() => _CommandPageState();
}

class _CommandPageState extends State<CommandPage> {
  final TextEditingController _snList = TextEditingController();
  final TextEditingController _dataType = TextEditingController(text: '131');
  final TextEditingController _paras = TextEditingController(text: '{}');
  final List<Map<String, dynamic>> _process = [];

  String _commandKey = 'start';
  String? _selectedBatchId;
  bool _running = false;

  static const commandLabels = {
    'start': '下发录音（开始录音）',
    'stop': '结束录音',
    'online': '开机录音（REC_ONLINE）',
    'offline': '开机不录音（REC_OFFLINE）',
    'poweroff': '关机',
    'reboot': '关机重启',
    'heartbeat': '主动心跳包',
    'custom': '自定义指令',
  };

  @override
  void initState() {
    super.initState();
    RecordStore.instance.addListener(_onStoreChanged);
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    RecordStore.instance.removeListener(_onStoreChanged);
    _snList.dispose();
    _dataType.dispose();
    _paras.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final codes = await ScanInput.open(context);
    if (codes == null || codes.isEmpty || !mounted) return;
    setState(() {
      final current = _snList.text.trim();
      _snList.text = [if (current.isNotEmpty) current, ...codes].join('\n');
    });
  }

  List<String> _parseSns() {
    return _snList.text
        .split(RegExp(r'[\s,，]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  Future<void> _runBatch() async {
    final sns = _parseSns();
    if (sns.isEmpty) {
      AppLogger.instance.error('请先输入或扫描至少一个 SM 码');
      return;
    }
    setState(() {
      _running = true;
      _process.clear();
    });
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i < sns.length; i++) {
      final sn = sns[i];
      setState(() {
        _process.add({'SM码': sn, '指令': commandLabels[_commandKey], '结果': '执行中', '详情': '${i + 1}/${sns.length}'});
      });
      try {
        final device = await widget.api.queryDevice(sn);
        final baselineId = await widget.api.latestCommandId(sn: sn, visitTenantId: device.tenantId);
        final since = DateTime.now().millisecondsSinceEpoch;
        String ackCommand;
        String usedPlatform = '';
        List<String> triedPlatforms = const [];
        String? rejectReason;
        var rejected = false;
        var baseHeartbeatId = 0;
        if (_commandKey == 'heartbeat' || _commandKey == 'custom') {
          final dataType = _commandKey == 'heartbeat' ? '131' : _dataType.text.trim();
          if (dataType.isEmpty) throw Exception('dataType 不能为空');
          Map<String, dynamic> paras = {};
          if (_commandKey == 'custom' && _paras.text.trim().isNotEmpty) {
            paras = Map<String, dynamic>.from(_parseParas(_paras.text));
          }
          // 自定义指令在新平台不会写终结回执，用"心跳表是否新增记录"作为送达证据。
          baseHeartbeatId = await widget.api.latestHeartbeatId(sn);
          final outcome = await widget.api.sendCustomCommand(
            device: device, dataType: dataType, paras: paras);
          usedPlatform = outcome.platformName;
          triedPlatforms = outcome.tried;
          ackCommand = '自定义指令';
        } else {
          final spec = _standardSpec(_commandKey);
          final outcome = await widget.api.sendStandardCommand(
            deviceId: device.deviceId,
            command: spec['command']!,
            params: spec['params']!,
            visitTenantId: device.tenantId,
            sn: sn,
            baselineId: baselineId,
          );
          usedPlatform = outcome.platformName;
          triedPlatforms = outcome.tried;
          rejected = outcome.rejected;
          rejectReason = outcome.rejectReason;
          ackCommand = spec['command']!;
        }
        // 标准指令被平台拒收时，回执是【立即】写入的（实测 0 秒内就有），
        // 用短超时去取回执就能拿到平台原文原因，不必干等；被接受时设备 ACK
        // 可能到 20~25 秒才回（平台内部 15 秒 ACK 窗口之后还会补写成功），
        // 所以给到 40 秒，避免"设备其实执行了，App 却判超时"。
        final ack = await widget.api.waitCommandAck(
          sn: sn,
          sinceMs: since,
          command: ackCommand,
          visitTenantId: device.tenantId,
          baselineId: baselineId,
          timeout: rejected ? const Duration(seconds: 6) : const Duration(seconds: 40),
        );
        var success = ack?.success == true;
        var heartbeatProof = false;
        if (!success && ackCommand == '自定义指令') {
          // 新平台把自定义指令的记录一直停在 status=0，设备却已经回心跳。
          // 心跳 id 增长 = 指令确实送到了设备。
          heartbeatProof = await widget.api.latestHeartbeatId(sn) > baseHeartbeatId;
          if (heartbeatProof) success = true;
        }
        final row = <String, dynamic>{
          'SM码': sn,
          '指令': commandLabels[_commandKey],
          '结果': success ? '成功' : '失败',
          '详情': success
              ? (heartbeatProof
                  ? '设备已回心跳（平台未给自定义指令终结回执）| 平台=$usedPlatform'
                  : '设备应答成功 | 平台=$usedPlatform')
              : (ack?.failReason ??
                  rejectReason ??
                  (rejected
                      ? '所有平台都拒收（设备不属于已配置的平台）：'
                          '${triedPlatforms.isEmpty ? '-' : triedPlatforms.join(' / ')}'
                          '。请到「更多 → 平台管理」添加该设备的平台'
                      : '40 秒内没收到回执：设备可能已掉电/离线或 MQTT 正在重连'
                          '（最后一次心跳 ${device.heartbeatAgeMinutes} 分钟前）')),
          '时间': DateTime.now().toIso8601String(),
          'deviceId': device.deviceId,
          'deviceNo': device.deviceNo,
          'tenantId': device.tenantId,
          '平台': usedPlatform,
          'dataType': device.rawPayload['dataType']?.toString() ?? '',
          '4g_rssi': device.rssi,
          'deviceVer': device.firmware,
        };
        rows.add(row);
        setState(() {
          _process[_process.length - 1] = row;
        });
      } catch (e) {
        AppLogger.instance.error('批量下发 $sn 失败：$e');
        final row = <String, dynamic>{
          'SM码': sn,
          '指令': commandLabels[_commandKey],
          '结果': '失败',
          '详情': '$e',
          '时间': DateTime.now().toIso8601String(),
        };
        rows.add(row);
        setState(() {
          _process[_process.length - 1] = row;
        });
      }
    }
    final batch = CommandBatchRecord(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      command: commandLabels[_commandKey]!,
      createdAt: DateTime.now(),
      rows: rows,
    );
    await RecordStore.instance.addCommandBatch(batch);
    if (mounted) {
      setState(() {
        _running = false;
        _selectedBatchId = batch.id;
      });
    }
    AppLogger.instance.info('批量下发完成，共 ${rows.length} 台');
  }

  Map<String, dynamic> _parseParas(String text) {
    try {
      final value = jsonDecode(text);
      if (value is Map) return Map<String, dynamic>.from(value);
    } catch (_) {}
    throw Exception('paras 必须是 JSON 对象，例如 {"interval":"200"}');
  }

  Map<String, String> _standardSpec(String key) {
    switch (key) {
      case 'start':
        return {'command': '开始录音', 'params': ''};
      case 'stop':
        return {'command': '结束录音', 'params': ''};
      case 'online':
        return {'command': '切换录音模式', 'params': '{"recordMode":"REC_ONLINE"}'};
      case 'offline':
        return {'command': '切换录音模式', 'params': '{"recordMode":"REC_OFFLINE"}'};
      case 'poweroff':
        return {'command': '关机', 'params': ''};
      case 'reboot':
        return {'command': '重启', 'params': ''};
      default:
        throw Exception('未知指令');
    }
  }

  CommandBatchRecord? get _selectedBatch {
    for (final b in RecordStore.instance.commandBatches) {
      if (b.id == _selectedBatchId) return b;
    }
    return RecordStore.instance.commandBatches.isEmpty ? null : RecordStore.instance.commandBatches.first;
  }

  @override
  Widget build(BuildContext context) {
    final batch = _selectedBatch;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        SectionCard(
          title: '输入容器',
          child: Column(
            children: [
              DebugZone(
                name: '批量SM码输入框',
                parent: '输入容器',
                child: TextField(
                  controller: _snList,
                  enabled: !_running,
                  minLines: 5,
                  maxLines: 5,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                  decoration: const InputDecoration(
                    labelText: 'SM码列表',
                    hintText: '一行一个 SM 码，也可用逗号/空格分隔',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('扫码输入'),
                      onPressed: _running ? null : _scan,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.send),
                      label: Text(_running ? '下发中…' : '开启批量下发'),
                      onPressed: _running ? null : _runBatch,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        SectionCard(
          title: '执行容器',
          child: _process.isEmpty
              ? const SizedBox(height: 80, child: Center(child: Text('暂无执行过程')))
              : ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _process.length,
                  itemBuilder: (context, index) {
                    final row = _process[index];
                    final result = row['结果']?.toString() ?? '';
                    final color = result == '成功'
                        ? Colors.green
                        : result == '失败'
                            ? Colors.red
                            : Colors.orange;
                    return ListTile(
                      dense: true,
                      title: Text('${row['SM码']} | ${row['指令']}'),
                      subtitle: Text('${row['详情']}'),
                      trailing: Text(result, style: TextStyle(color: color, fontWeight: FontWeight.bold)),
                    );
                  },
                ),
        ),
        SectionCard(
          title: '配置容器',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _commandKey,
                items: commandLabels.entries
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: _running ? null : (v) => setState(() => _commandKey = v ?? 'start'),
                decoration: const InputDecoration(labelText: '下发指令', border: OutlineInputBorder()),
              ),
              if (_commandKey == 'custom' || _commandKey == 'heartbeat') ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _dataType,
                  enabled: !_running && _commandKey == 'custom',
                  decoration: const InputDecoration(
                    labelText: 'dataType',
                    hintText: '例如 131',
                    helperText: '设备号、SN、消息ID、topic 由 App 自动生成',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _paras,
                  enabled: !_running && _commandKey == 'custom',
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'paras（可选 JSON 对象）',
                    hintText: '{}',
                    helperText: '粘贴格式：{"interval":"200"}；不需要可填 {}',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ],
          ),
        ),
        SectionCard(
          title: '记录容器',
          child: Column(
            children: [
              if (RecordStore.instance.commandBatches.isNotEmpty)
                DropdownButtonFormField<String>(
                  initialValue: batch?.id,
                  items: RecordStore.instance.commandBatches
                      .map((b) => DropdownMenuItem(
                            value: b.id,
                            child: Text('${b.createdAt.toString().substring(0, 19)} | ${b.command} | ${b.rows.length}台'),
                          ))
                      .toList(),
                  onChanged: (v) => setState(() => _selectedBatchId = v),
                  decoration: const InputDecoration(labelText: '选择批次', border: OutlineInputBorder()),
                ),
              const SizedBox(height: 8),
              RecordTable(rows: batch == null ? const [] : RecordStore.instance.commandBatchTable(batch)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: batch == null ? null : () => RecordStore.instance.exportCommandCsv(batch),
                    child: const Text('导出这张表格'),
                  ),
                  OutlinedButton(
                    onPressed: RecordStore.instance.commandBatches.isEmpty ? null : RecordStore.instance.exportAllCommandCsv,
                    child: const Text('导出全部表格'),
                  ),
                  OutlinedButton(
                    onPressed: batch == null ? null : () => RecordStore.instance.deleteCommandBatch(batch.id),
                    child: const Text('删除这张表格'),
                  ),
                  OutlinedButton(
                    onPressed: RecordStore.instance.commandBatches.isEmpty ? null : RecordStore.instance.clearCommandBatches,
                    child: const Text('删除全部表格'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

