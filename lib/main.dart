import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'scan_input/scan_input.dart';

void main() {
  runApp(const HelloApp());
}

class HelloApp extends StatelessWidget {
  const HelloApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '你好Demo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _heartbeat = 0;
  Timer? _timer;

  /// 扫码输入模块返回的一行一个码。
  List<String>? _scanCodes;

  @override
  void initState() {
    super.initState();
    debugPrint('=== 你好Demo 启动成功 ===');
    debugPrint('build mode: ${kDebugMode ? "debug" : "release"}');
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _heartbeat++);
      debugPrint('心跳 $_heartbeat 次，运行中...');
    });
    // 启动时恢复扫码配置与黑白名单（黑箱子内部状态）。
    ScanInput.config.load();
    ScanInput.codeLists.load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// 黑箱子唯一调用点：进扫码 → 返回一串文本数据。
  Future<void> _openScanInput() async {
    final codes = await ScanInput.open(context);
    if (codes == null) return;
    if (!mounted) return;
    setState(() => _scanCodes = codes);
    debugPrint('[扫码模块] 返回 ${codes.length} 行：\n${codes.join('\n')}');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('你好Demo'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.waving_hand, size: 72, color: Colors.orange),
              const SizedBox(height: 24),
              const Text(
                '欢迎使用',
                style: TextStyle(fontSize: 36, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Text(
                '心跳：$_heartbeat 次',
                style: const TextStyle(fontSize: 18, color: Colors.grey),
              ),
              const SizedBox(height: 32),

              // ★ 扫码输入入口按钮（黑箱子）
              FilledButton.icon(
                icon: const Icon(Icons.qr_code_scanner, size: 22),
                label: const Text('扫码输入', style: TextStyle(fontSize: 18)),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 28, vertical: 14),
                ),
                onPressed: _openScanInput,
              ),
              const SizedBox(height: 8),
              const Text('扫码个数设为 1 时，扫到即自动返回一行',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),

              // 扫码返回的结果（一行一个码）
              if (_scanCodes != null) ...[
                const SizedBox(height: 24),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.checklist, size: 18),
                            const SizedBox(width: 6),
                            Text('扫码结果（${_scanCodes!.length} 行）',
                                style: const TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.w600)),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SelectableText(
                          _scanCodes!.isEmpty
                              ? '（空）'
                              : _scanCodes!.join('\n'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 15),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
