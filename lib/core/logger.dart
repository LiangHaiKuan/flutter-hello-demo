import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

class AppLogger extends ChangeNotifier {
  AppLogger._();

  static final AppLogger instance = AppLogger._();

  final List<String> _lines = [];
  String? _lastCommand;
  String? get lastCommand => _lastCommand;
  List<String> get lines => List.unmodifiable(_lines);

  void info(String message) {
    final now = DateTime.now();
    final stamp = '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';
    _lines.add('[$stamp] $message');
    if (_lines.length > 500) _lines.removeAt(0);
    debugPrint('[C3] $message');
    notifyListeners();
  }

  void error(String message) => info('❌ $message');

  void command(String command) {
    _lastCommand = command;
    info('下发指令：$command');
  }

  void clear() {
    _lines.clear();
    notifyListeners();
  }

  String exportText() => _lines.join('\n');
}

String prettyJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);
