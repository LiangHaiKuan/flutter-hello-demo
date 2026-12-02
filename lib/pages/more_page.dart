import 'package:flutter/material.dart';

import '../core/debug_gesture.dart';
import '../widgets/floating_log_window.dart';
import '../widgets/section_card.dart';

class MorePage extends StatelessWidget {
  const MorePage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        SectionCard(
          title: '更多',
          child: Column(
            children: [
              DebugZone(
                name: '日志入口',
                parent: '更多页面',
                child: ListTile(
                  leading: const Icon(Icons.terminal),
                  title: const Text('日志'),
                  subtitle: const Text('打开可拖动、缩放的悬浮调试日志'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => FloatingLogWindow.show(context),
                ),
              ),
              const Divider(height: 1),
              DebugZone(
                name: '待开发入口',
                parent: '更多页面',
                child: const ListTile(
                  leading: Icon(Icons.construction),
                  title: Text('待开发'),
                  subtitle: Text('后续功能预留'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
