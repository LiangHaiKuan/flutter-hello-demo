import 'dart:async';

import '../ble/ble_link.dart';
import 'burn_config.dart';
import 'burn_protocol.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 一次烧录动作（发 → 等回包 → 补结束指令）。
///
/// 只管"怎么发、怎么判"，不管界面。断不断开由调用方决定
/// （现场流程是：成功 → 发结束指令 → 断开 → 回搜索页）。
/// ═══════════════════════════════════════════════════════════════════
class BurnSession {
  BurnSession(this.link);

  final BleLink link;

  /// 发一包完整数据，等设备回包。
  ///
  /// [payload] 是已经拼好的整包（SN 模式 = 固定头 + ASCII，HEX 模式 = 表格原文）。
  Future<BurnOutcome> burn(List<int> payload) async {
    final cfg = BurnConfig.instance;
    final sentHex = BurnProtocol.bytesToHex(payload);
    final received = <int>[];
    final completer = Completer<BurnVerdict>();

    if (!link.isReady) {
      return BurnOutcome(
        verdict: BurnVerdict.sendError,
        sentHex: sentHex,
        detail: '蓝牙没连上（或连接已断），先回搜索页重新连接',
      );
    }

    final sub = link.inbound.listen((chunk) {
      received.addAll(chunk);
      final verdict = BurnProtocol.judge(
        received,
        okReply: cfg.okReply,
        failReply: cfg.failReply,
      );
      if (verdict != null && !completer.isCompleted) {
        completer.complete(verdict);
      }
    });

    try {
      final packets = BurnProtocol.split(payload, cfg.chunkBytes);
      for (final packet in packets) {
        final ok = await link.write(packet);
        if (!ok) {
          return BurnOutcome(
            verdict: BurnVerdict.sendError,
            sentHex: sentHex,
            receivedHex: BurnProtocol.bytesToHex(received),
            detail: link.error ?? '写入失败',
          );
        }
        await Future<void>.delayed(Duration(milliseconds: cfg.gapMs));
      }

      final verdict = await completer.future.timeout(
        Duration(milliseconds: cfg.timeoutMs),
        onTimeout: () => BurnVerdict.timeout,
      );

      if (verdict == BurnVerdict.ok) {
        // 设备已确认写入成功：补发结束指令，让它退出烧录状态
        await _sendFinish(cfg);
      }

      return BurnOutcome(
        verdict: verdict,
        sentHex: sentHex,
        receivedHex: BurnProtocol.bytesToHex(received),
        detail: verdict == BurnVerdict.timeout
            ? '等了 ${(cfg.timeoutMs / 1000).toStringAsFixed(1)} 秒没收到回包，'
                '检查设备是否已进老化状态、是否离得太远'
            : '',
      );
    } finally {
      await sub.cancel();
    }
  }

  /// 结束指令：发完停一下，让设备收全，再交给调用方断开。
  Future<void> _sendFinish(BurnConfig cfg) async {
    final bytes = BurnProtocol.hexToBytes(cfg.finishHex);
    if (bytes.isEmpty) return;
    for (final packet in BurnProtocol.split(bytes, cfg.chunkBytes)) {
      await link.write(packet);
      await Future<void>.delayed(Duration(milliseconds: cfg.gapMs));
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
}
