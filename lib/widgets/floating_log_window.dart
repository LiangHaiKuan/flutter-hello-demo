import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/logger.dart';

class FloatingLogWindow {
  static OverlayEntry? _entry;

  static void show(BuildContext context) {
    if (_entry != null) return;
    final overlay = Overlay.of(context);
    _entry = OverlayEntry(builder: (_) => const _FloatingLogPanel());
    overlay.insert(_entry!);
  }

  static void hide() {
    _entry?.remove();
    _entry = null;
  }
}

class _FloatingLogPanel extends StatefulWidget {
  const _FloatingLogPanel();

  @override
  State<_FloatingLogPanel> createState() => _FloatingLogPanelState();
}

class _FloatingLogPanelState extends State<_FloatingLogPanel> {
  static const double _handle = 16.0; // 缩放热区宽度，加大到 16px 便于手指拖动
  static const double _minW = 240.0;
  static const double _minH = 140.0;

  Offset _position = const Offset(24, 80);
  Size _size = const Size(520, 300);
  bool _minimized = false;
  bool _selectMode = false;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    AppLogger.instance.addListener(_onLog);
  }

  void _onLog() {
    if (!mounted) return;
    setState(() {});
    // 文本选择模式下不自动跳到底，否则会打断用户正在进行的框选操作。
    if (_selectMode) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    AppLogger.instance.removeListener(_onLog);
    _scroll.dispose();
    super.dispose();
  }

  void _resize(String edge, DragUpdateDetails details) {
    setState(() {
      var left = _position.dx;
      var top = _position.dy;
      var right = left + _size.width;
      var bottom = top + _size.height;
      if (edge.contains('left')) left += details.delta.dx;
      if (edge.contains('right')) right += details.delta.dx;
      if (edge.contains('top')) top += details.delta.dy;
      if (edge.contains('bottom')) bottom += details.delta.dy;
      if (right - left < _minW) {
        if (edge.contains('left')) left = right - _minW;
        if (edge.contains('right')) right = left + _minW;
      }
      if (bottom - top < _minH) {
        if (edge.contains('top')) top = bottom - _minH;
        if (edge.contains('bottom')) bottom = top + _minH;
      }
      _position = Offset(left, top);
      _size = Size(right - left, bottom - top);
    });
  }

  Widget _handleBox(String edge) {
    final isVertical = edge.contains('left') || edge.contains('right');
    return Positioned(
      left: edge.contains('left') ? 0 : (edge.contains('right') ? null : _handle),
      right: edge.contains('right') ? 0 : null,
      top: edge.contains('top') ? 0 : (edge.contains('bottom') ? null : _handle),
      bottom: edge.contains('bottom') ? 0 : null,
      width: isVertical ? _handle : null,
      height: isVertical ? null : _handle,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) => _resize(edge, d),
        child: Container(color: Colors.transparent),
      ),
    );
  }

  void _copyLine(String line) {
    Clipboard.setData(ClipboardData(text: line));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('已复制该行日志'),
        duration: Duration(milliseconds: 800),
      ),
    );
  }

  /// 复制当前全部日志，并附带一行说明方便对方识别来源。
  void _copyAll() {
    final text = AppLogger.instance.exportText();
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('已复制全部日志（${AppLogger.instance.lines.length} 行）'),
        duration: const Duration(milliseconds: 900),
      ),
    );
  }

  /// 打开系统级文本选择（选中后可复制任意片段）。
  /// 用 Overlay 里的独立 SelectionArea 实现，避免和长按定位手势冲突。
  void _enableTextSelection() {
    setState(() => _selectMode = true);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('已进入文本选择模式：长按选中文字，可自由框选后复制'),
        duration: Duration(milliseconds: 1200),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    final left = _position.dx.clamp(0.0, (screen.width - 80).clamp(0.0, double.infinity));
    final top = _position.dy.clamp(0.0, (screen.height - 80).clamp(0.0, double.infinity));
    final width = _minimized ? 260.0 : _size.width.clamp(_minW, screen.width);
    final height = _minimized ? 48.0 : _size.height.clamp(_minH, screen.height);

    return Positioned(
      left: left,
      top: top,
      width: width,
      height: height,
      child: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(8),
        color: const Color(0xFFF7F9FC),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) => setState(() => _position += d.delta),
                  child: Container(
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    color: const Color(0xFFE8EEF7),
                    child: Row(
                      children: [
                        const Icon(Icons.terminal, size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _selectMode
                                ? '调试日志（文本选择模式：长按框选复制）'
                                : '调试日志（拖动标题移动 / 四边缩放）',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          tooltip: _selectMode ? '退出文本选择模式' : '文本选择模式（可框选复制）',
                          // 注意：Icons.text_select / Icons.selection_off 在 Flutter 3.50 不存在，
                          // 这里用确实存在的 select_all / close。
                          icon: Icon(_selectMode ? Icons.close : Icons.select_all, size: 18),
                          onPressed: () {
                            if (_selectMode) {
                              setState(() => _selectMode = false);
                            } else {
                              _enableTextSelection();
                            }
                          },
                        ),
                        IconButton(
                          tooltip: '复制全部日志',
                          icon: const Icon(Icons.copy_all, size: 18),
                          onPressed: _copyAll,
                        ),
                        IconButton(
                          tooltip: '清空',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: AppLogger.instance.clear,
                        ),
                        IconButton(
                          tooltip: '最小化',
                          icon: Icon(_minimized ? Icons.open_in_full : Icons.minimize, size: 18),
                          onPressed: () => setState(() => _minimized = !_minimized),
                        ),
                        IconButton(
                          tooltip: '最大化',
                          icon: const Icon(Icons.crop_square, size: 18),
                          onPressed: () => setState(() {
                            _minimized = false;
                            _position = const Offset(8, 8);
                            _size = Size(screen.width - 16, screen.height - 16);
                          }),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: FloatingLogWindow.hide,
                        ),
                      ],
                    ),
                  ),
                ),
                if (!_minimized)
                  Expanded(
                    // 文本选择模式：整块日志用 SelectionArea 包裹，
                    // 系统级选择手柄可任意框选，复制走系统菜单。
                    child: _selectMode
                        ? SelectionArea(
                            child: ListView.builder(
                              controller: _scroll,
                              padding: const EdgeInsets.all(8),
                              itemCount: AppLogger.instance.lines.length,
                              itemBuilder: (context, index) {
                                final line = AppLogger.instance.lines[index];
                                return Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: SelectableText(
                                    line,
                                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                                  ),
                                );
                              },
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            padding: const EdgeInsets.all(8),
                            itemCount: AppLogger.instance.lines.length,
                            itemBuilder: (context, index) {
                              final line = AppLogger.instance.lines[index];
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onLongPress: () => _copyLine(line),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Text(
                                    line,
                                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
              ],
            ),
            // 缩放热区放在最上层，确保能接收到拖拽手势
            if (!_minimized) ...[
              _handleBox('left'),
              _handleBox('right'),
              _handleBox('top'),
              _handleBox('bottom'),
            ],
          ],
        ),
      ),
    );
  }
}
