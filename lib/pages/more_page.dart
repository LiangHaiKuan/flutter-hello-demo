import 'package:flutter/material.dart';

import '../core/debug_gesture.dart';
import '../core/platform_config.dart';
import '../data/api_client.dart';
import '../widgets/floating_log_window.dart';
import '../widgets/section_card.dart';
import 'platform_page.dart';

class MorePage extends StatelessWidget {
  const MorePage({
    super.key,
    required this.api,
    required this.onPlatformsChanged,
  });

  final ApiClient api;

  /// 平台配置变更后回调（重建 ApiClient 并重新登录）。
  final Future<void> Function() onPlatformsChanged;

  @override
  Widget build(BuildContext context) {
    final platforms = PlatformStore.instance.platforms;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        SectionCard(
          title: '平台',
          child: Column(
            children: [
              DebugZone(
                name: '平台管理入口',
                parent: '更多页面',
                child: ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: const Text('平台管理'),
                  subtitle: Text(
                    platforms.isEmpty
                        ? '尚未配置平台'
                        : '${platforms.length} 个平台：'
                            '${platforms.map((p) => p.displayName).join(' / ')}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => PlatformPage(
                        api: api,
                        onChanged: onPlatformsChanged,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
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
