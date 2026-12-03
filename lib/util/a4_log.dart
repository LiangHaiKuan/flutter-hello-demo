import 'dart:developer' as dev;

import 'package:flutter/foundation.dart';

/// 全局日志中枢（A4 批量 OTA 专用）。
///
/// 设计目的：OTA 传输过程中协议层每包都要打一行（含 256 字节 hex），
/// 每秒数千行，会把窗口刷爆、且 `debugPrint` 的节流队列满了会**直接丢消息**，
/// 导致产线真正关心的中文阶段日志看不见。
///
/// 因此分两级：
/// - [stage]  阶段日志：中文、低频、**永远输出**（产线阅读用）。
///              统一带 ASCII 前缀 `[A4STAGE]`，方便 findstr 过滤。
/// - [detail] 细节日志：逐包传输、hex dump 等高频日志，**默认关闭**。
///
/// 【需要看底层协议细节时】把 [verbose] 改成 true（本文件改一行即可），
/// 或重新编译时用 `--dart-define=A4_VERBOSE=true`。
class A4Log {
  A4Log._();

  /// 是否输出逐包细节日志（默认 false，产线模式）。
  static bool verbose = const bool.fromEnvironment('A4_VERBOSE', defaultValue: false);

  /// 阶段日志：中文、低频、始终输出。
  static void stage(String msg) {
    _emit('★ $msg');
  }

  /// 细节日志：高频噪音，仅 [verbose] 为 true 时输出。
  static void detail(String msg) {
    if (!verbose) return;
    _emit('· $msg');
  }

  static void _emit(String msg) {
    // 用 print 而不是 debugPrint：debugPrint 有节流队列，
    // 高频日志时会把消息丢掉（产线中文日志"消失"的根因）。
    final line = '[A4STAGE] $msg';
    if (kDebugMode) {
      // ignore: avoid_print
      print(line);
    } else {
      dev.log(line, name: 'A4STAGE');
    }
  }
}
