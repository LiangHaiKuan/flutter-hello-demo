import 'dart:convert';
import 'dart:typed_data';

/// ═══════════════════════════════════════════════════════════════════
/// 指令模型（蓝牙参数容器里的「指令容器」）
///
/// 一条指令 = 一次「写入特征」+ 可选的「回包校验」：
///   1. 下发 [text]（按 [format] 解释成字节）；
///   2. 若勾选「成功指令」：等设备回包，回包里**包含**成功指令内容才算通过；
///      若同时勾选「失败指令」：回包先比对失败指令，命中直接判失败；
///   3. 等 [timeoutMs] 仍未比对通过 → 这条判失败；
///   4. 通过后等 [nextDelayMs] 再下发下一条。
///
/// 全部指令通过 → 主动断开，连下一台。
/// ═══════════════════════════════════════════════════════════════════

/// 指令文本的解释方式。
enum CmdFormat {
  /// 16 进制：`FF 55 AA 02 90 01 00`（空格 / 逗号 / 连字符 / 0x 前缀都兼容）。
  hex,

  /// ASCII / 文本：直接按 UTF-8 编码成字节，如 `AT+VER?`。
  ascii;

  String get label => this == CmdFormat.hex ? '16进制' : 'ASCII';

  static CmdFormat fromName(String? name) {
    return name == 'ascii' ? CmdFormat.ascii : CmdFormat.hex;
  }

  String get id => this == CmdFormat.hex ? 'hex' : 'ascii';
}

/// 超时 / 延时的默认值（毫秒）——用户指定。
const int kDefaultCmdTimeoutMs = 100;
const int kDefaultCmdNextDelayMs = 100;

class SendCommand {
  SendCommand({
    String text = '',
    this.checkSuccess = false,
    String successText = '',
    this.checkFail = false,
    String failText = '',
    this.timeoutMs = kDefaultCmdTimeoutMs,
    this.nextDelayMs = kDefaultCmdNextDelayMs,
    this.format = CmdFormat.hex,
  })  : text = text,
        successText = successText,
        failText = failText;

  /// 下发指令原文。
  String text;

  /// 是否比对「成功指令」（复选框，默认不勾）。
  bool checkSuccess;

  /// 成功指令文本。
  String successText;

  /// 是否比对「失败指令」（复选框，默认不勾）。
  bool checkFail;

  /// 失败指令文本。
  String failText;

  /// 等回包的超时（毫秒），默认 100。
  int timeoutMs;

  /// 本条完成后到下一条的延时（毫秒），默认 100。
  int nextDelayMs;

  /// 文本解释方式，默认 16 进制。
  CmdFormat format;

  SendCommand clone() => SendCommand(
        text: text,
        checkSuccess: checkSuccess,
        successText: successText,
        checkFail: checkFail,
        failText: failText,
        timeoutMs: timeoutMs,
        nextDelayMs: nextDelayMs,
        format: format,
      );

  /// 是否需要等回包（任一校验勾选即需要）。
  bool get needReply => checkSuccess || checkFail;

  // -------------------- 校验 --------------------

  /// 检查这条指令配置是否可用。返回 null = 可下发，否则返回中文原因。
  String? validate({int index = 0}) {
    final tag = '第 ${index + 1} 条指令';
    if (text.trim().isEmpty) return '$tag：下发指令不能为空';
    if (format == CmdFormat.hex && parseHexBytes(text) == null) {
      return '$tag：下发指令不是合法的 16 进制（示例：FF 55 AA 01）';
    }
    if (checkSuccess && successText.trim().isEmpty) {
      return '$tag：勾选了「成功指令」但内容为空';
    }
    if (checkFail && failText.trim().isEmpty) {
      return '$tag：勾选了「失败指令」但内容为空';
    }
    if (checkSuccess &&
        format == CmdFormat.hex &&
        parseHexBytes(successText) == null) {
      return '$tag：成功指令不是合法的 16 进制';
    }
    if (checkFail && format == CmdFormat.hex && parseHexBytes(failText) == null) {
      return '$tag：失败指令不是合法的 16 进制';
    }
    // 只勾了成功校验却没勾失败校验时，若两条文本内容相同会永远判成功优先，
    // 这种情况没有歧义，不拦。
    if (timeoutMs < 10) return '$tag：超时时间不能小于 10ms';
    if (nextDelayMs < 0) return '$tag：下一条延时不能为负';
    return null;
  }

  /// 下发指令的字节（已保证 validate 通过）。
  Uint8List get sendBytes => encodeText(text, format);

  /// 成功指令的比对「指纹」（连续大写 hex 串，便于 contains 比较）。
  String? get successNeedle => checkSuccess ? _needleOf(successText) : null;

  /// 失败指令的比对指纹。
  String? get failNeedle => checkFail ? _needleOf(failText) : null;

  String? _needleOf(String raw) {
    if (raw.trim().isEmpty) return null;
    if (format == CmdFormat.hex) {
      final bytes = parseHexBytes(raw);
      if (bytes == null) return null;
      return compactHex(bytes);
    }
    return compactHex(Uint8List.fromList(utf8.encode(raw)));
  }

  // -------------------- 持久化 --------------------

  Map<String, dynamic> toJson() => {
        'text': text,
        'chkSuccess': checkSuccess,
        'success': successText,
        'chkFail': checkFail,
        'fail': failText,
        'timeoutMs': timeoutMs,
        'nextDelayMs': nextDelayMs,
        'format': format.id,
      };

  static SendCommand fromJson(Map<String, dynamic> j) => SendCommand(
        text: (j['text'] ?? '').toString(),
        checkSuccess: j['chkSuccess'] == true,
        successText: (j['success'] ?? '').toString(),
        checkFail: j['chkFail'] == true,
        failText: (j['fail'] ?? '').toString(),
        timeoutMs: (j['timeoutMs'] as num?)?.toInt() ?? kDefaultCmdTimeoutMs,
        nextDelayMs:
            (j['nextDelayMs'] as num?)?.toInt() ?? kDefaultCmdNextDelayMs,
        format: CmdFormat.fromName(j['format']?.toString()),
      );
}

// ═══════════════════════════════════════════════════════════════════
// 编解码工具
// ═══════════════════════════════════════════════════════════════════

/// 解析 16 进制文本 → 字节。非法返回 null。
///
/// 兼容写法：`FF 55 AA`、`ff,55,aa`、`FF-55-AA`、`0xFF 0x55`、`FF55AA`。
Uint8List? parseHexBytes(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return Uint8List(0);
  // 去掉 0x / 0X 前缀
  s = s.replaceAll(RegExp(r'0[xX]'), ' ');
  // 分隔符统一成空格
  s = s.replaceAll(RegExp(r'[,;:\-_/]'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (s.isEmpty) return Uint8List(0);
  final out = <int>[];
  for (final token in s.split(' ')) {
    if (token.isEmpty) continue;
    if (token.length > 2) return null; // 必须是 1~2 位十六进制
    final v = int.tryParse(token, radix: 16);
    if (v == null) return null;
    out.add(v & 0xFF);
  }
  return Uint8List.fromList(out);
}

/// 文本（按指定格式）→ 字节。
Uint8List encodeText(String raw, CmdFormat format) {
  if (format == CmdFormat.hex) {
    return parseHexBytes(raw) ?? Uint8List(0);
  }
  return Uint8List.fromList(utf8.encode(raw));
}

/// 字节 → `FF 55 AA`（带空格，日志/记录用）。
String spacedHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(' ');

/// 字节 → `FF55AA`（连续，比对用）。
String compactHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join();

/// 字节 → 可显示的 ASCII（不可见字符用 . 代替），日志里附带给人看。
String readableAscii(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b >= 0x20 && b <= 0x7E ? String.fromCharCode(b) : '.');
  }
  return sb.toString();
}
