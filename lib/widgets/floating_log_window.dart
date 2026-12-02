import 'package:flutter/material.dart';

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
  Offset _position = const Offset(24, 80);
  Size _size = const Size(520, 300);
  bool _minimized = false;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    AppLogger.instance.addListener(_onLog);
  }

  void _onLog() {
    if (!mounted) return;
    setState(() {});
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
      if (right - left < 260) right = left + 260;
      if (bottom - top < 120) bottom = top + 120;
      _position = Offset(left, top);
      _size = Size(right - left, bottom - top);
    });
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    final left = _position.dx.clamp(0.0, (screen.width - 80).clamp(0.0, double.infinity));
    final top = _position.dy.clamp(0.0, (screen.height - 80).clamp(0.0, double.infinity));
    final width = _minimized ? 260.0 : _size.width.clamp(260.0, screen.width);
    final height = _minimized ? 48.0 : _size.height.clamp(120.0, screen.height);

    return Positioned(
      left: left,
      top: top,
      width: width,
      height: height,
      child: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(8),
        color: const Color(0xFFF7F9FC),
        child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 8,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanUpdate: (d) => _resize('left', d),
              ),
            ),
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: 8,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanUpdate: (d) => _resize('right', d),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 8,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanUpdate: (d) => _resize('top', d),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 8,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanUpdate: (d) => _resize('bottom', d),
              ),
            ),
            Column(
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
                        const Expanded(child: Text('调试日志（可拖动/四边缩放）')),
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
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.all(8),
                      itemCount: AppLogger.instance.lines.length,
                      itemBuilder: (context, index) => Text(
                        AppLogger.instance.lines[index],
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
