import 'dart:async';

import '../ble/ble_link.dart';
import 'burn_config.dart';
import 'burn_protocol.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 一次烧录动作（发 → 等回包 → 需要时补结束指令）。
///
/// 只管"怎么发、怎么判"，不管界面。断不断开由调用方决定
/// （现场流程是：成功 → 发结束指令 → 断开 → 回搜索页）。
///
/// 协议参数全部来自当前系列的 [BurnConfig]，因此自营和 T11 走同一段代码、
/// 各用各的判定方式和时序。
/// ═══════════════════════════════════════════════════════════════════
class BurnSession {
  BurnSession(this.link);

  final BleLink link;

  /// 发一包完整数据，等设备回包。
  ///
  /// [payload] 是已经拼好的整包（SN 模式 = 固定头 + ASCII，表格整包模式 = 原文）。
  Future<BurnOutcome> burn(List<int> payload) async {
    final cfg = BurnConfig.instance;
    final sentHex = BurnProtocol.bytesToHex(payload);

    if (!link.isReady) {
      return BurnOutcome(
        verdict: BurnVerdict.sendError,
        sentHex: sentHex,
        detail: '蓝牙没连上（或连接已断），先回搜索页重新连接',
      );
    }

    final matcher = ReplyMatcher(
      judge: cfg.spec.judge,
      okReply: cfg.okReply,
      failReply: cfg.failReply,
      sentBytes: payload,
    );
    final completer = Completer<BurnVerdict>();
    final stopwatch = Stopwatch()..start();
    // 计时从「开始发送」算，和旧 App 一致
    final verdictFuture = completer.future.timeout(
      Duration(milliseconds: cfg.timeoutMs),
      onTimeout: () => BurnVerdict.timeout,
    );

    final sub = link.inbound.listen((chunk) {
      final verdict = matcher.feed(chunk);
      if (verdict != null && !completer.isCompleted) {
        completer.complete(verdict);
      }
    });

    try {
      final packets = BurnProtocol.split(payload, cfg.chunkBytes);
      for (var i = 0; i < packets.length; i++) {
        // 最后一包开始发 = 整帧即将完整送达，从这一刻起才认设备回包。
        // 之前收到的字节只可能是回显或者上一台的残留，一律不认。
        if (i == packets.length - 1) matcher.beginJudging();

        final ok = await link.write(packets[i]);
        if (!ok) {
          stopwatch.stop();
          return BurnOutcome(
            verdict: BurnVerdict.sendError,
            sentHex: sentHex,
            receivedHex: matcher.receivedHex,
            detail: link.error ?? '写入失败',
            echoDropped: matcher.echoDropped,
            elapsedMs: stopwatch.elapsedMilliseconds,
          );
        }
        await Future<void>.delayed(Duration(milliseconds: cfg.gapMs));
      }

      // 发完至少再等一会（T11 原版 800ms），期间早回包就不用干等
      if (cfg.minWaitMs > 0) {
        await Future.any<void>([
          completer.future,
          Future<void>.delayed(Duration(milliseconds: cfg.minWaitMs)),
        ]);
      }

      final verdict = await verdictFuture;
      stopwatch.stop();

      if (verdict == BurnVerdict.ok) {
        // 设备已确认写入成功：有结束指令才补发（自营有，T11 没有）
        await _sendFinish(cfg);
      }

      final note = verdict == BurnVerdict.timeout
          ? '等了 ${(cfg.timeoutMs / 1000).toStringAsFixed(1)} 秒没收到回包，'
              '检查设备是否已进老化状态、是否离得太远'
          : '';

      return BurnOutcome(
        verdict: verdict,
        sentHex: sentHex,
        receivedHex: matcher.receivedHex,
        detail: note,
        echoDropped: matcher.echoDropped,
        elapsedMs: stopwatch.elapsedMilliseconds,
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
