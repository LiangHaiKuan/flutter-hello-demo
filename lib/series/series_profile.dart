import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../burn/burn_mode.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 系列档案 —— 整个 App 的「地基」。
///
/// 一个系列 = 一份 [SeriesProfile]，只描述三件事：
///   1. 它叫什么（显示用）；
///   2. **怎么在蓝牙广播里认出它**（[BleMatchRule]，各系列唯一的差别）；
///   3. 连上之后用哪套 GATT 通道说话（[SeriesProtocol]，全线统一）。
///
/// 至于「连上之后干什么活」（烧录 / OTA / 下发指令 / 读数据 …），**不在这里**，
/// 那是各分支自己的业务层（本分支是 `lib/ui/burn_method_page.dart` 起的烧录流程）。
///
/// 新增一个系列：在 `series_registry.dart` 里加一条，广播规则和协议参数填对，
/// 其它地方一行都不用改。
/// ═══════════════════════════════════════════════════════════════════

/// 扫进来的码，怎么变成「要找的那台设备」。
enum SeriesCodeMode {
  /// 不用码：扫描列表里人工勾选（通用系列）。
  noCode,

  /// 广播包（manufacturerData）里带这个码 —— 自营 SN 码系列。
  codeInBroadcast,

  /// 蓝牙名称 = 固定前缀 + 码的尾号（T11：`InnAIO-` + 尾号）。
  namePrefixWithTail,

  /// 蓝牙名称就是码本身（C3 工牌：`ZEEKR20260101800009`）。
  nameIsCode,
}

// ───────────────────────────────────────────────────────────────────
// 广播包匹配规则（策略）
// ───────────────────────────────────────────────────────────────────

/// 一条广播包「是不是我这个系列」的判定规则。
///
/// 全部实现都在本文件，选一个塞进 [SeriesProfile.defaultRule] 即可；
/// 需要新花样（比如按 MAC 段、按厂商自定义字段）就加一个子类。
abstract class BleMatchRule {
  const BleMatchRule();

  /// 这条广播包是否属于本系列。
  bool matches(ScanResult result);

  /// 界面上给现场人员看的一句话说明。
  String get description;
}

/// 不过滤：附近所有 BLE 设备都列出来（通用系列用）。
class AnyDeviceRule extends BleMatchRule {
  const AnyDeviceRule();

  @override
  bool matches(ScanResult result) => true;

  @override
  String get description => '不过滤，列出附近全部 BLE 设备';
}

/// 蓝牙名称以固定前缀开头（T11：`InnAIO-`）。
class NamePrefixRule extends BleMatchRule {
  const NamePrefixRule(this.prefix);

  final String prefix;

  @override
  bool matches(ScanResult result) =>
      _name(result).toUpperCase().startsWith(prefix.toUpperCase());

  @override
  String get description => '蓝牙名称以 "$prefix" 开头';
}

/// 蓝牙名称完全等于目标名（C3：SM 码即广播名）。
class NameExactRule extends BleMatchRule {
  const NameExactRule(this.target);

  final String target;

  @override
  bool matches(ScanResult result) =>
      _name(result).toUpperCase() == target.trim().toUpperCase();

  @override
  String get description => '蓝牙名称等于 "$target"';
}

/// 蓝牙名称包含关键字（系列名/型号标识）。
class NameContainsRule extends BleMatchRule {
  const NameContainsRule(this.keyword);

  final String keyword;

  @override
  bool matches(ScanResult result) =>
      _name(result).toUpperCase().contains(keyword.toUpperCase());

  @override
  String get description => '蓝牙名称包含 "$keyword"';
}

/// 广播 manufacturerData 里含有指定字节序列（自营 SN 码系列）。
class BroadcastContainsRule extends BleMatchRule {
  const BroadcastContainsRule(this.value, {this.label});

  /// 要匹配的内容：纯十六进制（`AA BB`）或普通文本（SM 码）。
  final String value;

  /// 界面上显示的名字，默认用 [value]。
  final String? label;

  @override
  bool matches(ScanResult result) {
    final needle = _toBytes(value);
    if (needle.isEmpty) return true;
    for (final data in result.advertisementData.manufacturerData.values) {
      if (_contains(data, needle)) return true;
    }
    return false;
  }

  @override
  String get description => '广播数据包含 "${label ?? value}"';
}

/// 广播里带某个服务 UUID（设备主动广播自己提供什么服务时用）。
class BroadcastServiceRule extends BleMatchRule {
  const BroadcastServiceRule(this.serviceUuid);

  final String serviceUuid;

  @override
  bool matches(ScanResult result) => result.advertisementData.serviceUuids
      .any((g) => g.str.toLowerCase() == serviceUuid.toLowerCase());

  @override
  String get description => '广播里带服务 $serviceUuid';
}

// ───────────────────────────────────────────────────────────────────
// 连接协议（全线统一）
// ───────────────────────────────────────────────────────────────────

/// 连上设备之后，走哪套 GATT 服务/特征收发数据。
///
/// 默认就是本项目的 NUS 透明串口（Nordic UART Service）：
///   服务 6e400001 / 写入 6e400002 / 通知 6e400003
///
/// 各系列若真有差异，也只在这份档案里改，不用动连接代码。
class SeriesProtocol {
  const SeriesProtocol({
    this.serviceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e',
    this.writeCharUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e',
    this.notifyCharUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e',
    this.requestMtu = 247,
  });

  final String serviceUuid;
  final String writeCharUuid;
  final String notifyCharUuid;

  /// 连接后尝试申请的 MTU（Android 有效值 23~517，失败不影响收发）。
  final int requestMtu;

  /// 本项目统一的 NUS 串口协议。
  static const SeriesProtocol nus = SeriesProtocol();
}

// ───────────────────────────────────────────────────────────────────
// 烧录规格（每个系列自己的协议 / 列 / 入口，互不影响）
// ───────────────────────────────────────────────────────────────────

/// 回包怎么判"成功 / 失败"。
enum ReplyJudge {
  /// 在收到的字节流里扫签名（自营：`FF 55 AA 01 F4 01` / `… 00`）。
  ///
  /// 设备分包回、只回短包都能判，不用等整包收全。
  signature,

  /// 只累积「短包」（每次通知 ≤6 字节），累积整段**等于**才算
  /// （T11 原版：成功 `111111`、失败 `000000`）。
  ///
  /// 和旧 uni app 的 `checkResult` 一模一样：长包（回显/数据）只记录不判定，
  /// 防止出现一个 0x11 就误判成功。
  exactShort,
}

/// ═══════════════════════════════════════════════════════════════════
/// 一个系列的「烧录规格」—— 协议 + 列 + 入口，全部在这里。
///
/// 两个系列（自营 / T11）**完全独立**：
///   - 自营：三个入口，SN 自己拼包，回包按签名判；
///   - T11 ：两个入口，payload 直接取表格现成的列，回包按 `111111` 判。
///
/// 界面上「列配置 / 指令参数」的默认值全部来自这里；现场改过就存
/// 各自的配置文件，换系列不会互相污染。
/// ═══════════════════════════════════════════════════════════════════
class SeriesSpec {
  const SeriesSpec({
    required this.entries,
    this.snCol = 1,
    this.hexCol = 3,
    this.displayCol = 1,
    this.headerHex = '',
    this.finishHex = '',
    this.okReply = '',
    this.failReply = '',
    this.judge = ReplyJudge.signature,
    this.chunkBytes = 20,
    this.gapMs = 60,
    this.timeoutMs = 8000,
    this.minWaitMs = 0,
    this.nameKeyword = '',
    this.minRssi = -70,
    this.singlePacks = true,
    this.keepConnected = false,
    this.snColLabel = 'SM 码在第几列',
    this.hexColLabel = 'HEX 在第几列',
    this.protocolHint = '',
    this.payloadPrefix = '',
    this.minPayloadBytes = 0,
  });

  /// 本系列有哪些烧录入口（顺序即界面顺序）。
  final List<BurnMode> entries;

  /// SM 码在第几列（0 基，1 = B 列）。
  final int snCol;

  /// 整包 hex 在第几列（自营 D=3；T11 F=5）。
  final int hexCol;

  /// 表格列表里「显示给人看」的那一列（0 基，1 = B 列）。
  final int displayCol;

  /// 拼包固定头（自营 `FF55AA10F4`；T11 不拼包，留空）。
  final String headerHex;

  /// 成功后补发的结束指令（自营 `FF55AA02900100`；T11 没有）。
  final String finishHex;

  /// 成功回包 / 失败回包。
  final String okReply;
  final String failReply;

  /// 回包判定方式。
  final ReplyJudge judge;

  /// 每包字节 / 包间隔 / 等回包超时 / 发完最少等多久再判。
  final int chunkBytes;
  final int gapMs;
  final int timeoutMs;
  final int minWaitMs;

  /// 搜索过滤默认值：名称包含（空 = 不按名字过滤）+ 信号下限。
  final String nameKeyword;
  final int minRssi;

  /// 单个号码烧录是否自己拼包（T11 的"扫码输入"是查表取现成 payload）。
  final bool singlePacks;

  /// 成功后是否保持连接、留在原页（T11 扫码输入是这样，方便连续烧）。
  final bool keepConnected;

  /// 两个列配置在界面上的叫法（自营="SM 码列 / HEX 列"，T11="输入列 / 输出列"）。
  final String snColLabel;
  final String hexColLabel;

  /// 一句话协议说明，显示在系列头卡上（给现场看一眼就知道发的是什么）。
  final String protocolHint;

  /// 整包报文必须的开头（hex）。空 = 不校验。
  ///
  /// T11 是 `FF55AA`：导错表格 / 列号指到别的列时，这一行取出来的就不是本系列
  /// 的报文，发下去设备根本不认 —— 与其发垃圾数据，不如当场拦住。
  final String payloadPrefix;

  /// 整包最少多少字节（0 = 不校验）。
  ///
  /// T11 的整包是 46 字节，取错列时往往只剩几个字节，一并发出去就是白烧。
  final int minPayloadBytes;

  /// 自营系列：三个入口，自己拼包，回包按签名判，搜索不过滤名字。
  static const SeriesSpec own = SeriesSpec(
    entries: [BurnMode.single, BurnMode.tableSn, BurnMode.tableHex],
    snCol: 1, // B 列
    hexCol: 3, // D 列
    displayCol: 1, // 列表显示 B 列
    headerHex: 'FF55AA10F4',
    finishHex: 'FF55AA02900100',
    okReply: 'FF55AA01F401FF55AA002F',
    failReply: 'FF55AA01F400FF55AA002F',
    judge: ReplyJudge.signature,
    chunkBytes: 20,
    gapMs: 60,
    timeoutMs: 8000,
    minWaitMs: 0,
    nameKeyword: '', // 自营：默认不过滤名字，附近设备全列出来
    minRssi: -70,
    singlePacks: true,
    keepConnected: false,
    snColLabel: 'SM 码在第几列',
    hexColLabel: 'HEX 在第几列',
    protocolHint: '固定头 FF55AA10F4 + SN 的 ASCII，回包按 FF55AA01F4 01/00 判',
  );

  /// T11 系列：**1:1 照旧 uni app**（含协议，不含 UI）。
  ///
  ///   - 表格烧录：列表显示 B 列，发 F 列现成的整包；
  ///   - 扫码输入：输入码片段 → 查 B 列唯一匹配 → 发该行 F 列；
  ///   - 回包：短包累积 == `111111` / `000000`；
  ///   - 20 字节分包、间隔 60ms、至少等 800ms、超时 15s；
  ///   - 搜索默认名称包含 InnAIO、信号 ≥ -60。
  static const SeriesSpec t11 = SeriesSpec(
    entries: [BurnMode.tableRaw, BurnMode.lookup],
    snCol: 1, // B 列（码 / MAC）
    hexCol: 5, // F 列（现成 payload）
    displayCol: 1, // 列表显示 B 列
    headerHex: '',
    finishHex: '',
    okReply: '111111',
    failReply: '000000',
    judge: ReplyJudge.exactShort,
    chunkBytes: 20,
    gapMs: 60,
    timeoutMs: 15000,
    minWaitMs: 800,
    nameKeyword: 'InnAIO',
    minRssi: -60,
    singlePacks: false,
    keepConnected: true,
    snColLabel: '输入列（码）',
    hexColLabel: '输出列（整包）',
    protocolHint: '表格里的整包原样发，回包按 111111 / 000000 判（同旧版 App）',
    payloadPrefix: 'FF55AA',
    minPayloadBytes: 20,
  );
}

// ───────────────────────────────────────────────────────────────────
// 系列档案
// ───────────────────────────────────────────────────────────────────

class SeriesProfile {
  const SeriesProfile({
    required this.id,
    required this.displayName,
    required this.description,
    required this.icon,
    required this.codeMode,
    required this.defaultRule,
    this.tag = '可用',
    this.accent = const Color(0xFF1976D2),
    this.smPrefix = '',
    this.bleNamePrefix = '',
    this.protocol = SeriesProtocol.nus,
    this.spec = SeriesSpec.own,
    this.available = true,
  });

  /// 系列标识（日志/记录目录用，别写中文）。
  final String id;

  /// 界面上显示的名字。
  final String displayName;

  /// 选择页上的一句话说明。
  final String description;

  /// 选择页/工作台的图标。
  final IconData icon;

  /// 状态标签（基座/可用/占坑…）。
  final String tag;

  /// 主题色，用于区分系列。
  final Color accent;

  /// 扫码得到的码怎么用。
  final SeriesCodeMode codeMode;

  /// 没有码的时候（手动扫描），怎么认出该系列的设备。
  final BleMatchRule defaultRule;

  /// SM 码的固定前缀（如 `C2010B`），用于把完整码归一化出尾号。
  final String smPrefix;

  /// 蓝牙名称的固定前缀（如 `InnAIO-`）。
  final String bleNamePrefix;

  /// 连上之后用的 GATT 通道。
  final SeriesProtocol protocol;

  /// 本系列的烧录规格（入口 / 列 / 协议 / 回包判定），与其它系列互不影响。
  final SeriesSpec spec;

  /// 是否已经做好。
  ///
  /// false = 占坑待开发：选择页上照样列出来（让现场知道这个型号在规划里），
  /// 但点进去只提示「待开发」，不会进烧录流程。
  final bool available;

  /// 扫到的码 → 本次要找的设备的匹配规则。
  ///
  /// [SeriesCodeMode.noCode] 的系列直接用默认规则（扫描勾选）。
  BleMatchRule ruleForCode(String code) {
    final raw = code.trim();
    if (raw.isEmpty) return defaultRule;
    switch (codeMode) {
      case SeriesCodeMode.noCode:
        return defaultRule;
      case SeriesCodeMode.nameIsCode:
        return NameExactRule(raw);
      case SeriesCodeMode.namePrefixWithTail:
        final tail = extractTail(raw);
        if (tail == null) return defaultRule;
        return NameExactRule('$bleNamePrefix$tail');
      case SeriesCodeMode.codeInBroadcast:
        return BroadcastContainsRule(raw);
    }
  }

  /// 从「完整 SM 码 / 蓝牙名 / 纯尾号」里统一剥出尾号。
  ///
  /// 三种输入指同一台设备，现场人员不用记该扫哪种。
  String? extractTail(String token) {
    var t = token.trim();
    if (t.isEmpty) return null;
    final upper = t.toUpperCase();
    if (bleNamePrefix.isNotEmpty &&
        upper.startsWith(bleNamePrefix.toUpperCase())) {
      t = t.substring(bleNamePrefix.length);
    } else if (smPrefix.isNotEmpty && upper.startsWith(smPrefix.toUpperCase())) {
      t = t.substring(smPrefix.length);
    }
    t = t.trim();
    return t.isEmpty ? null : t;
  }

  /// 当前系列「怎么找设备」的一句话说明，直接显示在工作台上。
  String get routingHint => switch (codeMode) {
        SeriesCodeMode.noCode => '本系列不用扫码：扫描附近设备后人工勾选',
        SeriesCodeMode.codeInBroadcast => '扫码后按广播包内容匹配设备',
        SeriesCodeMode.namePrefixWithTail =>
          '扫码后按「$bleNamePrefix + 尾号」匹配蓝牙名',
        SeriesCodeMode.nameIsCode => '扫码后按蓝牙名（= 码本身）精确匹配',
      };
}

// ───────────────────────────────────────────────────────────────────
// 内部小工具
// ───────────────────────────────────────────────────────────────────

/// 取设备名字做匹配。
///
/// Android 上 [BluetoothDevice.platformName] 就是广播里的设备名（系统扫描后
/// 会缓存，比单次广播里的 localName 更稳）；不用已废弃的
/// `advertisementData.localName`，省得跟着插件版本飘。
String _name(ScanResult result) => result.device.platformName;

List<int> _toBytes(String value) {
  final compact = value.replaceAll(RegExp(r'[\s:,-]'), '');
  final isHex = compact.isNotEmpty &&
      compact.length.isEven &&
      RegExp(r'^[0-9a-fA-F]+$').hasMatch(compact);
  if (isHex) {
    final out = <int>[];
    for (var i = 0; i < compact.length; i += 2) {
      out.add(int.parse(compact.substring(i, i + 2), radix: 16));
    }
    return out;
  }
  return value.codeUnits;
}

bool _contains(List<int> haystack, List<int> needle) {
  if (needle.isEmpty || haystack.length < needle.length) return false;
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var hit = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        hit = false;
        break;
      }
    }
    if (hit) return true;
  }
  return false;
}
