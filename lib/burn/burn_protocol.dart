import 'dart:convert';

import '../series/series_profile.dart';

/// 一次烧录的结果。
enum BurnVerdict {
  /// 设备明确回成功。
  ok,

  /// 设备明确回失败。
  fail,

  /// 超时没收到完整回包。
  timeout,

  /// 发送都没发出去（蓝牙断了 / 没有写入通道）。
  sendError,
}

/// 一次烧录的完整结局（给界面弹窗用）。
class BurnOutcome {
  BurnOutcome({
    required this.verdict,
    required this.sentHex,
    this.receivedHex = '',
    this.detail = '',
    this.echoDropped = 0,
    this.elapsedMs = 0,
  });

  final BurnVerdict verdict;

  /// 本次实际发下去的全部字节（hex）。
  final String sentHex;

  /// 设备回的全部字节（hex）。
  final String receivedHex;

  /// 失败时的补充说明。
  final String detail;

  /// 本次被认成「设备回显」而丢掉的包数（诊断用）。
  final int echoDropped;

  /// 从开始发到出结果用了多久。
  final int elapsedMs;

  bool get isOk => verdict == BurnVerdict.ok;

  String get verdictLabel => switch (verdict) {
        BurnVerdict.ok => '烧录成功',
        BurnVerdict.fail => '写入失败',
        BurnVerdict.timeout => '设备无响应',
        BurnVerdict.sendError => '发送失败',
      };
}

/// ═══════════════════════════════════════════════════════════════════
/// 烧录协议：拼包 / 分包 / 回包判定。
///
/// 全部是纯函数，不碰蓝牙，方便对着串口日志核对。
/// ═══════════════════════════════════════════════════════════════════
class BurnProtocol {
  BurnProtocol._();

  /// 去掉空格/换行/冒号，统一大写。
  static String cleanHex(String raw) =>
      raw.replaceAll(RegExp(r'[\s:,\-]'), '').toUpperCase();

  /// 是否是可用的十六进制串（偶数位、只含 0-9A-F）。
  static bool isHex(String raw) {
    final h = cleanHex(raw);
    return h.isNotEmpty && h.length.isEven && RegExp(r'^[0-9A-F]+$').hasMatch(h);
  }

  static List<int> hexToBytes(String raw) {
    final h = cleanHex(raw);
    final out = <int>[];
    for (var i = 0; i + 1 < h.length; i += 2) {
      out.add(int.parse(h.substring(i, i + 2), radix: 16));
    }
    return out;
  }

  static String bytesToHex(List<int> bytes) => bytes
      .map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();

  /// 带空格的分组显示：`FF 55 AA 10 F4`。
  static String prettyHex(String raw) {
    final h = cleanHex(raw);
    final parts = <String>[];
    for (var i = 0; i + 1 < h.length; i += 2) {
      parts.add(h.substring(i, i + 2));
    }
    return parts.join(' ');
  }

  /// SN 转 ASCII 字节。SN 是数字/字母，一个字符一个字节。
  ///
  /// 用宽松模式：表格里混进全角/中文/乱码字符时，替换成 `?` 而不是抛异常
  /// （以前这里会直接崩，整页变成灰屏）。
  static List<int> asciiBytes(String sn) =>
      const AsciiCodec(allowInvalid: true).encode(sn.trim());

  /// 单个号码 / 表格 SN 的拼包：固定头 + SN 的 ASCII。
  ///
  /// 例：SN `2603190102400001` → `FF 55 AA 10 F4` + `32 36 30 33 …`
  static List<int> buildSnPayload(String headerHex, String sn) {
    final body = <int>[];
    body.addAll(hexToBytes(headerHex));
    body.addAll(asciiBytes(sn));
    return body;
  }

  /// 表格 HEX 烧录：内容本身就是组装好的整包，直接用。
  static List<int> buildRawPayload(String hex) => hexToBytes(hex);

  /// 按每包字节数切分（Nordic UART 默认 20 字节一包）。
  static List<List<int>> split(List<int> bytes, int chunkBytes) {
    final size = chunkBytes <= 0 ? 20 : chunkBytes;
    final out = <List<int>>[];
    for (var i = 0; i < bytes.length; i += size) {
      out.add(bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size));
    }
    return out;
  }

  /// 判定"成功/失败回包"用的签名。
  ///
  /// 只取前 6 个字节就够区分：`FF 55 AA 01 F4 01` vs `… 00`。
  /// 设备分包回、或只回了短包，也能立刻判出来，不用等 14 字节收全。
  static List<int> _signature(String replyHex) {
    final bytes = hexToBytes(replyHex);
    if (bytes.length <= 6) return bytes;
    return bytes.sublist(0, 6);
  }

  /// 在已收到的字节流里找成功/失败签名。
  ///
  /// 返回 null = 还没收到可判定的内容（继续等）。
  /// 成功和失败签名都在时，取**先出现**的那个。
  static BurnVerdict? judge(
    List<int> received, {
    required String okReply,
    required String failReply,
  }) {
    final okSig = _signature(okReply);
    final failSig = _signature(failReply);
    if (okSig.isEmpty && failSig.isEmpty) return null;

    final n = received.length;
    for (var i = 0; i < n; i++) {
      if (okSig.isNotEmpty && _matchAt(received, i, okSig)) {
        return BurnVerdict.ok;
      }
      if (failSig.isNotEmpty && _matchAt(received, i, failSig)) {
        return BurnVerdict.fail;
      }
    }
    return null;
  }

  static bool _matchAt(List<int> haystack, int offset, List<int> needle) {
    if (offset + needle.length > haystack.length) return false;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[offset + j] != needle[j]) return false;
    }
    return true;
  }

  /// 把 SN 里的冒号/空格/横线去掉，只做大写归一（用于"已烧录"判重）。
  static String normalizeCode(String raw) =>
      raw.trim().toUpperCase().replaceAll(RegExp(r'[\s:,\-]'), '');

  /// 整包体检：返回 null = 没问题；否则返回一句人话（给现场看）。
  ///
  /// [prefix] 是必须的开头（空 = 不查），[minBytes] 是最少字节数（0 = 不查）。
  static String? payloadProblem(
    String hex, {
    String prefix = '',
    int minBytes = 0,
  }) {
    final h = cleanHex(hex);
    if (h.isEmpty) return '这一行没有报文（整包列是空的）';
    if (!isHex(h)) return '整包不是合法十六进制（含非 0-9A-F 字符）';
    if (minBytes > 0 && h.length ~/ 2 < minBytes) {
      return '整包只有 ${h.length ~/ 2} 字节，不像一帧完整报文（至少要 $minBytes 字节）';
    }
    final p = cleanHex(prefix);
    if (p.isNotEmpty && !h.startsWith(p)) {
      final head = h.length <= 8 ? h : h.substring(0, 8);
      return '整包开头是 $head，不是本系列要求的 $p —— 多半是导错表格或列号指到了别的列';
    }
    return null;
  }
}

/// ═══════════════════════════════════════════════════════════════════
/// 回包判定器 —— 每来一包喂一次，命中就返回结论。
///
/// 两套判定都支持，由系列规格的 [ReplyJudge] 决定：
///   - [ReplyJudge.signature]  ：扫签名（自营，FF55AA01F4 01/00）；
///   - [ReplyJudge.exactShort] ：短包累积整段等于（T11，111111/000000）。
///
/// 后者是旧 uni app `checkResult` 的逐行复刻：**只有 ≤6 字节的通知才参与
/// 累积**，长包（设备回显 / 数据）只记录，防止其中一个 0x11 被误判成功。
/// ═══════════════════════════════════════════════════════════════════
class ReplyMatcher {
  ReplyMatcher({
    required this.judge,
    required this.okReply,
    required this.failReply,
    this.sentBytes = const <int>[],
  }) : _judging = judge == ReplyJudge.signature;

  final ReplyJudge judge;
  final String okReply;
  final String failReply;

  /// 本次要发下去的字节，用来识别「设备回显」。
  ///
  /// 透明串口模块会把收到的数据原样回吐一遍。回显字节和真实回包走同一条
  /// 通知通道，如果不认出来，回显里凑巧出现的 `11 11 11` 就会被当成成功。
  final List<int> sentBytes;

  /// 收到的全部字节（为了给现场看"设备到底回了啥"）。
  final List<int> _all = <int>[];

  /// 参与判定的短包累积（exactShort 用）。
  final List<int> _acc = <int>[];

  /// 是否已进入「可以判定」阶段。
  ///
  /// exactShort（T11）必须等整包发完才开始认：设备不可能在收全一帧之前
  /// 就回成功，发之前收到的字节只可能是上一台的残留或回显。
  bool _judging;

  /// 被认成回显、丢掉的包数（诊断用）。
  int echoDropped = 0;

  /// 设备发来的原始数据全量 hex。
  String get receivedHex => BurnProtocol.bytesToHex(_all);

  /// 当前累积到判定缓存里的内容（诊断用）。
  String get accHex => BurnProtocol.bytesToHex(_acc);

  bool get judging => _judging;

  /// 正式开始认回包：整包都发出去了，此前的字节一律作废。
  void beginJudging() {
    _judging = true;
    _acc.clear();
  }

  /// 喂一包设备发来的数据；返回 null = 还判不出来（继续等）。
  BurnVerdict? feed(List<int> chunk) {
    if (chunk.isEmpty) return null;
    _all.addAll(chunk);

    if (judge == ReplyJudge.signature) {
      return BurnProtocol.judge(
        _all,
        okReply: okReply,
        failReply: failReply,
      );
    }

    // 还没发完：只记录，不判（此时来的都是回显/残留）
    if (!_judging) return null;

    // 回显：这一包能在「刚发出去的数据」里原样找到 → 不是回包
    if (_isEcho(chunk)) {
      echoDropped++;
      return null;
    }

    // exactShort：只累积短包，整段严格相等才算
    if (chunk.length > 6) return null;

    final ok = BurnProtocol.cleanHex(okReply);
    final fail = BurnProtocol.cleanHex(failReply);
    final target = ok.length >= fail.length ? ok : fail;
    if (target.isEmpty) return null;

    // ACK 只可能是 0x11 / 0x00 两种字节；混进别的字节说明这是设备回显/数据，
    // 直接清零重来（否则环境里的零星 0x11 会慢慢凑成「111111」→ 假成功）
    for (final b in chunk) {
      if (b != 0x11 && b != 0x00) {
        _acc.clear();
        return null;
      }
    }

    var candidate = [..._acc, ...chunk];
    var h = BurnProtocol.bytesToHex(candidate);
    if (h == ok) return BurnVerdict.ok;
    if (h == fail) return BurnVerdict.fail;

    // 超过预期长度还没命中：不是 ACK。用这一包重新开始（防止无限累积后误判）
    if (h.length >= target.length) {
      candidate = [...chunk];
      h = BurnProtocol.bytesToHex(candidate);
      if (h == ok) return BurnVerdict.ok;
      if (h == fail) return BurnVerdict.fail;
    }
    _acc
      ..clear()
      ..addAll(candidate);
    return null;
  }

  /// 这一包是不是「把我们刚发出去的数据回吐回来」。
  ///
  /// 判据：长度 ≥4 字节、且能在 [sentBytes] 里原样找到一段。
  /// 只对 ≥4 字节的包做，是为了不把 3 字节的 `111111` / `000000` 误吞掉。
  bool _isEcho(List<int> chunk) {
    if (sentBytes.isEmpty || chunk.length < 4) return false;
    final n = chunk.length;
    for (var i = 0; i + n <= sentBytes.length; i++) {
      var hit = true;
      for (var j = 0; j < n; j++) {
        if (sentBytes[i + j] != chunk[j]) {
          hit = false;
          break;
        }
      }
      if (hit) return true;
    }
    return false;
  }
}
