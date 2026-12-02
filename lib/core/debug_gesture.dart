import 'package:flutter/material.dart';

import 'logger.dart';

/// 全软件长按定位：输出当前区域名称、父容器名称和控件实际类型。
class DebugZone extends StatelessWidget {
  const DebugZone({
    super.key,
    required this.name,
    required this.parent,
    required this.child,
  });

  final String name;
  final String parent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPress: () {
        AppLogger.instance.info(
          '[长按定位] 名称=$name | 父容器=$parent | '
          '控件=${child.runtimeType} | Key=${child.key ?? '无'}',
        );
      },
      child: child,
    );
  }
}
