import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'logger.dart';

/// 全软件长按定位：输出当前区域名称、父容器名称和控件实际类型，
/// 并把定位信息复制到剪贴板，方便直接粘贴给 AI 定位代码。
class DebugZone extends StatelessWidget {
  const DebugZone({
    super.key,
    required this.name,
    required this.parent,
    required this.child,
    this.extraText,
  });

  final String name;
  final String parent;
  final Widget child;

  /// 可选：长按要一并复制的文本（例如日志行内容）。
  final String? extraText;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPress: () {
        final buffer = StringBuffer(
          '[长按定位] 名称=$name | 父容器=$parent | '
          '控件=${child.runtimeType} | Key=${child.key ?? '无'}',
        );
        final extra = extraText;
        if (extra != null && extra.isNotEmpty) {
          buffer.writeln();
          buffer.write(extra);
        }
        final text = buffer.toString();
        AppLogger.instance.info(text.replaceAll('\n', ' | '));
        Clipboard.setData(ClipboardData(text: text));
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('已复制定位信息到剪贴板'),
            duration: Duration(milliseconds: 900),
          ),
        );
      },
      child: child,
    );
  }
}
