import 'dart:convert';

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
  });

  final BurnVerdict verdict;

  /// 本次实际发下去的全部字节（hex）。
  final String sentHex;

  /// 设备回的全部字节（hex）。
  final String receivedHex;

  /// 失败时的补充说明。
  final String detail;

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
  static List<int> asciiBytes(String sn) => ascii.encode(sn.trim());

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
}
