import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 烧录流水日志 —— **每次烧录都留一条底**。
///
/// 为什么要有这个：T11 偶发「App 显示成功、设备却没反应」，十次里一次，
/// 光看界面根本查不出来。这里把「发了什么、收到什么、判定成什么、
/// 连的是哪台、烧的哪一行」全部落盘，下次现场再碰到，直接翻日志说话。
///
/// 存 `<应用文档目录>/SNBURN/burn_log.txt`，只保留最近 [_maxEntries] 条。
/// ═══════════════════════════════════════════════════════════════════
class BurnLog {
  BurnLog._();

  static const int _maxEntries = 120;

  static Future<File> _file() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}SNBURN');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}burn_log.txt');
  }

  /// 记一笔。
  static Future<void> add({
    required String seriesId,
    required String mode,
    required String device,
    required String code,
    required String sentHex,
    required String receivedHex,
    required String verdict,
    int echoDropped = 0,
    int elapsedMs = 0,
    String note = '',
  }) async {
    try {
      final file = await _file();
      final now = DateTime.now();
      final buf = StringBuffer()
        ..writeln('── ${_stamp(now)} ── $seriesId / $mode')
        ..writeln('设备：${device.isEmpty ? '(未知)' : device}')
        ..writeln('行码：${code.isEmpty ? '(空)' : code}')
        ..writeln('判定：$verdict · 用时 ${elapsedMs}ms · 丢弃回显 $echoDropped 包')
        ..writeln('发送：$sentHex')
        ..writeln('收到：${receivedHex.isEmpty ? '(无)' : receivedHex}');
      if (note.isNotEmpty) buf.writeln('说明：$note');
      buf.writeln();

      final old = await file.exists() ? await file.readAsString() : '';
      final merged = (old + buf.toString()).trimLeft();
      await file.writeAsString(_trim(merged));
    } catch (_) {
      // 日志写不进去不能影响烧录，静默
    }
  }

  /// 读全部（给日志页看）。
  static Future<String> read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return '';
      return await file.readAsString();
    } catch (e) {
      return '读取日志失败：$e';
    }
  }

  static Future<void> clear() async {
    try {
      final file = await _file();
      if (await file.exists()) await file.writeAsString('');
    } catch (_) {}
  }

  /// 只留最近 N 条（一条 6~8 行，按行裁最简单也最不会切坏）。
  static String _trim(String text) {
    final lines = text.split('\n');
    final keep = _maxEntries * 8;
    if (lines.length <= keep) return text;
    return lines.sublist(lines.length - keep).join('\n');
  }

  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }
}
