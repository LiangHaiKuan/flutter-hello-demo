import 'package:flutter/material.dart';

import '../core/logger.dart';
import '../core/platform_config.dart';
import '../data/api_client.dart';
import '../widgets/section_card.dart';

/// 平台管理：增删改平台入口、测试连通性、调整下发尝试顺序。
///
/// 这里是"后续再换平台"的答案——现场新增/替换平台时只需要在这里加一条，
/// 不用改代码重新编译 APK。
class PlatformPage extends StatefulWidget {
  const PlatformPage({
    super.key,
    required this.api,
    required this.onChanged,
  });

  final ApiClient api;

  /// 平台配置变更后回调，让上层重建 ApiClient 并重新登录。
  final Future<void> Function() onChanged;

  @override
  State<PlatformPage> createState() => _PlatformPageState();
}

class _PlatformPageState extends State<PlatformPage> {
  final Map<String, String> _testResult = {};
  final Map<String, bool> _testing = {};
  bool _busy = false;

  List<PlatformConfig> get _list => PlatformStore.instance.platforms;

  Future<void> _runTest(PlatformConfig cfg) async {
    setState(() => _testing[cfg.id] = true);
    final result = await widget.api.testPlatform(cfg);
    if (!mounted) return;
    setState(() {
      _testing[cfg.id] = false;
      _testResult[cfg.id] = result;
    });
    AppLogger.instance.info('平台连通性测试 ${cfg.displayName}：$result');
  }

  Future<void> _edit({PlatformConfig? existing}) async {
    final result = await showDialog<PlatformConfig>(
      context: context,
      builder: (_) => _PlatformDialog(
        existing: existing,
        newId: PlatformStore.instance.newId(),
      ),
    );
    if (result == null) return;
    setState(() => _busy = true);
    if (existing == null) {
      await PlatformStore.instance.add(result);
    } else {
      await PlatformStore.instance.update(result);
    }
    await widget.onChanged();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _delete(PlatformConfig cfg) async {
    if (_list.length <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('至少保留一个平台')),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('删除平台'),
        content: Text('确定删除「${cfg.displayName}」？\n这不会影响平台上的数据，只是 App 不再尝试它。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    await PlatformStore.instance.remove(cfg.id);
    await widget.onChanged();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _toggleEnabled(PlatformConfig cfg, bool value) async {
    setState(() => _busy = true);
    await PlatformStore.instance.update(cfg.copyWith(enabled: value));
    await widget.onChanged();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _moveToFirst(PlatformConfig cfg) async {
    setState(() => _busy = true);
    await PlatformStore.instance.moveToFirst(cfg.id);
    await widget.onChanged();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('平台管理'),
        actions: [
          IconButton(
            tooltip: '添加平台',
            icon: const Icon(Icons.add),
            onPressed: _busy ? null : () => _edit(),
          ),
        ],
      ),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.all(12),
            children: [
              SectionCard(
                title: '说明',
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    '当前只对接一个生产平台：http://39.108.176.89/iot/admin-api'
                    '（就是前端 http://39.108.176.89/iot/iot-app/device 那台服务器）。\n\n'
                    '只有需要多入口时才在这里添加：多套平台入口共用同一个数据库'
                    '（心跳、回执、录音哪套都能查到），但各自有独立的 MQTT 服务，'
                    '4G 设备只会连其中一套。\n\n'
                    'App 会按下面的顺序逐个尝试：错误的平台会当场拒收'
                    '（设备收不到任何东西，零副作用），换下一个继续发，成功那个会被记住。\n\n'
                    '换平台/加平台时，只要在这里改地址即可，不用改代码重装 APK。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
              SectionCard(
                title: '平台列表（按尝试顺序）',
                child: Column(
                  children: [
                    for (var i = 0; i < _list.length; i++) ...[
                      _platformTile(_list[i], i),
                      if (i != _list.length - 1) const Divider(height: 1),
                    ],
                    if (_list.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('还没有平台，点右上角 + 添加'),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                icon: const Icon(Icons.add),
                label: const Text('添加平台'),
                onPressed: _busy ? null : () => _edit(),
              ),
            ],
          ),
          if (_busy)
            const Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: LinearProgressIndicator(minHeight: 2),
            ),
        ],
      ),
    );
  }

  Widget _platformTile(PlatformConfig cfg, int index) {
    final test = _testResult[cfg.id];
    final testing = _testing[cfg.id] == true;
    final ok = test == '连接正常';
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: cfg.enabled
            ? Theme.of(context).colorScheme.primaryContainer
            : Theme.of(context).disabledColor.withValues(alpha: 0.2),
        child: Text('${index + 1}', style: const TextStyle(fontSize: 13)),
      ),
      title: Text(
        cfg.displayName,
        style: TextStyle(
          fontWeight: FontWeight.w500,
          color: cfg.enabled ? null : Theme.of(context).disabledColor,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(cfg.baseUrl, style: const TextStyle(fontSize: 11)),
          if (test != null)
            Text(
              test,
              style: TextStyle(
                fontSize: 11,
                color: ok ? Colors.green : Colors.red,
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (testing)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            IconButton(
              tooltip: '测试连接',
              icon: const Icon(Icons.wifi_tethering, size: 20),
              onPressed: () => _runTest(cfg),
            ),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'edit':
                  _edit(existing: cfg);
                  break;
                case 'first':
                  _moveToFirst(cfg);
                  break;
                case 'toggle':
                  _toggleEnabled(cfg, !cfg.enabled);
                  break;
                case 'delete':
                  _delete(cfg);
                  break;
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('编辑')),
              if (index != 0)
                const PopupMenuItem(value: 'first', child: Text('设为优先尝试')),
              PopupMenuItem(
                value: 'toggle',
                child: Text(cfg.enabled ? '停用此平台' : '启用此平台'),
              ),
              const PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlatformDialog extends StatefulWidget {
  const _PlatformDialog({this.existing, required this.newId});

  final PlatformConfig? existing;
  final String newId;

  @override
  State<_PlatformDialog> createState() => _PlatformDialogState();
}

class _PlatformDialogState extends State<_PlatformDialog> {
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final TextEditingController _user;
  late final TextEditingController _pwd;
  late final TextEditingController _tenant;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '');
    _url = TextEditingController(text: e?.baseUrl ?? '');
    _user = TextEditingController(text: e?.username ?? 'admin');
    _pwd = TextEditingController(text: e?.password ?? 'LXHL@20260901');
    _tenant = TextEditingController(text: e?.tenantId ?? '1');
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _user.dispose();
    _pwd.dispose();
    _tenant.dispose();
    super.dispose();
  }

  String? _error;

  void _submit() {
    final url = _url.text.trim();
    if (url.isEmpty) {
      setState(() => _error = '平台地址不能为空');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      setState(() => _error = '地址要以 http:// 或 https:// 开头');
      return;
    }
    final cfg = widget.existing != null
        ? widget.existing!.copyWith(
            name: _name.text.trim(),
            baseUrl: url,
            username: _user.text.trim(),
            password: _pwd.text,
            tenantId: _tenant.text.trim(),
          )
        : PlatformConfig(
            id: widget.newId,
            name: _name.text.trim(),
            baseUrl: url,
            username: _user.text.trim(),
            password: _pwd.text,
            tenantId: _tenant.text.trim(),
          );
    Navigator.pop(context, cfg);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '添加平台' : '编辑平台'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: '名称（便于区分）',
                hintText: '例如：生产平台 39',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _url,
              decoration: const InputDecoration(
                labelText: '接口地址（到 admin-api 为止）',
                hintText: 'https://xxx/iot/admin-api',
                helperText: '填到 /admin-api，不要带后面的 /system/... 路径',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _user,
              decoration: const InputDecoration(
                labelText: '账号', border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _pwd,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '密码', border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _tenant,
              decoration: const InputDecoration(
                labelText: 'tenant-id',
                helperText: '一般为 1',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}
