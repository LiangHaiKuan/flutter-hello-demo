import 'package:flutter/material.dart';

import 'core/logger.dart';
import 'core/platform_config.dart';
import 'data/api_client.dart';
import 'data/record_store.dart';
import 'pages/c3_test_page.dart';
import 'pages/command_page.dart';
import 'pages/more_page.dart';
import 'scan_input/scan_input.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  ScanInput.config.load();
  ScanInput.codeLists.load();
  await RecordStore.instance.load();
  // 平台列表必须在构造 ApiClient 之前加载：ApiClient 会按它建立各个平台会话。
  await PlatformStore.instance.load();
  runApp(const C3App());
}

class C3App extends StatelessWidget {
  const C3App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'C3-4G量产工具',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late ApiClient _api = ApiClient();
  int _index = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    AppLogger.instance.info('C3-4G量产工具启动');
    _login();
  }

  Future<void> _login() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _api.login();
      if (mounted) setState(() => _loading = false);
    } catch (e) {
      AppLogger.instance.error('登录失败：$e');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  /// 平台配置被修改后调用：重建 ApiClient（会话/令牌全部重建）并重新登录。
  Future<void> _reloadPlatforms() async {
    _api.close();
    _api = ApiClient();
    await _login();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _api.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off, size: 56, color: Colors.red),
                const SizedBox(height: 12),
                const Text('平台登录失败', style: TextStyle(fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(onPressed: _login, child: const Text('重试登录')),
                    OutlinedButton(
                      onPressed: () => setState(() {
                        _error = null;
                        _loading = false;
                      }),
                      child: const Text('先去平台管理'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    final pages = [
      C3TestPage(api: _api),
      CommandPage(api: _api),
      MorePage(api: _api, onPlatformsChanged: _reloadPlatforms),
    ];
    final enabled = PlatformStore.instance.enabledPlatforms;
    final platformLabel = enabled.isEmpty
        ? '未配置平台'
        : enabled.length == 1
            ? enabled.first.displayName
            : '${enabled.length} 个平台自动切换';
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('C3-4G量产工具', style: TextStyle(fontSize: 18)),
            Text(platformLabel,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: SafeArea(child: IndexedStack(index: _index, children: pages)),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.checklist), label: 'C3测试'),
          NavigationDestination(icon: Icon(Icons.send), label: '指令下发'),
          NavigationDestination(icon: Icon(Icons.more_horiz), label: '更多'),
        ],
      ),
    );
  }
}
