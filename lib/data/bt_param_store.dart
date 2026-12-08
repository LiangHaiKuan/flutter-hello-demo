import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../util/a4_log.dart';
import 'command_plan.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 蓝牙参数配置（按产品系列隔离 + 自动持久化 + 二维码分享）
///
/// 一个系列一份：服务 UUID / 写特征 UUID / 通知特征 UUID / 指令列表。
/// 存 `<应用文档目录>/<系列id>SEND/btparam.json`，卸载 App 才会清空。
///
/// **换系列 = 换整套参数**：A4 的指令集不会跑到 T11 头上。
/// ═══════════════════════════════════════════════════════════════════

/// 二维码文本的版本号。**格式一变就要 +1**，否则老二维码会被当新格式解析。
///
/// v1 格式（纯文本，一行一项，`|` 分隔 CMD 字段，`\|` 转义）：
/// ```
/// BLCFG1
/// SVC=6e400001-b5a3-f393-e0a9-e50e24dcca9e
/// WR=6e400002-b5a3-f393-e0a9-e50e24dcca9e
/// NTF=6e400003-b5a3-f393-e0a9-e50e24dcca9e
/// CMD=hex|FF55AA02900100|1|01|0||100|100
/// CMD=ascii|AT+VER?|1|OK|1|ERROR|100|100
/// ```
/// CMD 段字段：
/// 1 格式(hex/ascii) 2 下发指令 3 是否校验成功(1/0) 4 成功指令
/// 5 是否校验失败(1/0) 6 失败指令 7 超时ms 8 下一条延时ms
/// 9 指令名称（**可选**，可为空；没有这一段也能正常导入，名称留空）
/// ```
/// BLCFG1
/// SVC=6e400001-b5a3-f393-e0a9-e50e24dcca9e
/// WR=6e400002-b5a3-f393-e0a9-e50e24dcca9e
/// NTF=6e400003-b5a3-f393-e0a9-e50e24dcca9e
/// CMD=hex|FF55AA02900100|1|01|0||100|100|开机
/// CMD=ascii|AT+VER?|1|OK|1|ERROR|100|100|读版本
/// ```
///
/// 版本号说明：本 App 还没对外发布，指令名称直接做成 v1 的**可选第 9 段**，
/// 不另开 v2。解析侧对「只有 8 段」和「有 9 段」两种写法都认，
/// 手写的、早期试装版生成的老码一样能导入。
const int kQrFormatVersion = 1;

/// 二维码文本首行前缀（不带版本号）。
const String kQrMagic = 'BLCFG';

/// 默认 UUID：Nordic UART Service（A4 系列设备用的透明串口）。
/// 不是自家设备就在界面上改掉，改完自动保存。
const String kDefaultServiceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
const String kDefaultWriteUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
const String kDefaultNotifyUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

/// 二维码解析结果。
class QrParseResult {
  QrParseResult({
    required this.ok,
    this.message = '',
    this.version = 0,
    this.serviceUuid = '',
    this.writeUuid = '',
    this.notifyUuid = '',
    this.commands = const [],
    this.unknownLines = 0,
    this.hasNameField = false,
  });

  final bool ok;
  final String message;

  /// 二维码里声明的格式版本。
  final int version;
  final String serviceUuid;
  final String writeUuid;
  final String notifyUuid;
  final List<SendCommand> commands;

  /// 本版本不认识的字段行数（前向兼容：只提示，不报错）。
  final int unknownLines;

  /// 这份二维码的 CMD 段是否写了第 9 段（指令名称）。
  /// 老码只有 8 段，导入后名称为空。
  final bool hasNameField;

  /// 解析出的指令里有几条真的填了名称。
  int get namedCount => commands.where((c) => c.name.trim().isNotEmpty).length;
}

class BtParamStore extends ChangeNotifier {
  BtParamStore({this.seriesId = 'A4', bool autoLoad = true}) {
    if (autoLoad) unawaited(load());
  }

  /// 所属产品系列（决定文件名，实现各系列参数互相隔离）。
  final String seriesId;

  String _serviceUuid = kDefaultServiceUuid;
  String _writeUuid = kDefaultWriteUuid;
  String _notifyUuid = kDefaultNotifyUuid;
  final List<SendCommand> _commands = [SendCommand()];

  // ---- 通用系列（扫描勾选式）的配置，同样按系列隔离持久化 ----
  String _genericName = '';
  int _genericMinRssi = -60;
  int _genericMaxCount = 10;
  bool _voiceEnabled = true;

  /// 通用系列：蓝牙名称过滤（包含匹配，空 = 不过滤）。
  String get genericName => _genericName;

  /// 通用系列：信号强度下限（dBm）。
  int get genericMinRssi => _genericMinRssi;

  /// 通用系列：一次最多勾选/下发的台数。
  int get genericMaxCount => _genericMaxCount;

  /// 结果语音播报开关。
  bool get voiceEnabled => _voiceEnabled;

  set genericName(String v) => _setField(() => _genericName = v.trim());

  set genericMinRssi(int v) => _setField(() => _genericMinRssi = v);

  set genericMaxCount(int v) => _setField(() => _genericMaxCount = v);

  set voiceEnabled(bool v) => _setField(() => _voiceEnabled = v);

  /// 通用系列名称过滤逐字编辑用：只更新值 + 延迟存盘，不通知重建。
  void setGenericNameSilently(String v) {
    _genericName = v.trim();
    scheduleSave();
  }

  String get serviceUuid => _serviceUuid;
  String get writeUuid => _writeUuid;
  String get notifyUuid => _notifyUuid;
  List<SendCommand> get commands => List.unmodifiable(_commands);

  /// 至少一条指令（界面上不允许删到 0 条）。
  int get commandCount => _commands.length;

  /// 是否需要订阅通知（有任意一条指令要校验回包）。
  bool get needNotify => _commands.any((c) => c.needReply);

  bool _loaded = false;
  bool get loaded => _loaded;

  set serviceUuid(String v) => _setField(() => _serviceUuid = v.trim());

  set writeUuid(String v) => _setField(() => _writeUuid = v.trim());

  set notifyUuid(String v) => _setField(() => _notifyUuid = v.trim());

  /// 输入框逐字编辑用：只更新值 + 延迟存盘，不通知重建（避免光标跳动）。
  void setServiceUuidSilently(String v) {
    _serviceUuid = v.trim();
    scheduleSave();
  }

  void setWriteUuidSilently(String v) {
    _writeUuid = v.trim();
    scheduleSave();
  }

  void setNotifyUuidSilently(String v) {
    _notifyUuid = v.trim();
    scheduleSave();
  }

  void _setField(void Function() apply) {
    apply();
    notifyListeners();
    unawaited(save());
  }

  // -------------------- 指令增删 --------------------

  /// 加一条空指令（默认 HEX / 100ms / 100ms / 不校验）。
  void addCommand() {
    _commands.add(SendCommand());
    notifyListeners();
    unawaited(save());
  }

  /// 删除指定指令；只剩一条时不允许删（提示由界面负责）。
  bool removeCommandAt(int index) {
    if (_commands.length <= 1) return false;
    if (index < 0 || index >= _commands.length) return false;
    _commands.removeAt(index);
    notifyListeners();
    unawaited(save());
    return true;
  }

  /// 删除最后一条；只剩一条时不允许。
  bool removeLastCommand() => removeCommandAt(_commands.length - 1);

  /// 指令内容被界面改动后调用（字段是可变对象，改完通知 + 存盘）。
  void touch() {
    notifyListeners();
    unawaited(save());
  }

  Timer? _saveDebounce;

  /// 轻量变更（输入框逐字编辑）：只延迟存盘，**不触发重建**，
  /// 避免 TextField 重建导致光标跳动。
  void scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 500), () {
      unawaited(save());
    });
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    super.dispose();
  }

  // -------------------- 整体校验 --------------------

  /// 校验整套参数。返回 null = 可以开始下发，否则返回中文原因。
  String? validateAll() {
    if (_serviceUuid.trim().isEmpty) return '请填写服务 UUID';
    if (_writeUuid.trim().isEmpty) return '请填写发送特征 UUID';
    if (needNotify && _notifyUuid.trim().isEmpty) {
      return '有指令勾选了回包校验，必须填写通知特征 UUID';
    }
    if (_commands.isEmpty) return '至少要有一条指令';
    for (var i = 0; i < _commands.length; i++) {
      final err = _commands[i].validate(index: i);
      if (err != null) return err;
    }
    return null;
  }

  /// 指令摘要（进度页顶部显示用），如「3 条指令 · 带校验 2 条」。
  String get summary {
    final checked = _commands.where((c) => c.needReply).length;
    return '${_commands.length} 条指令'
        '${checked == 0 ? '' : ' · 带校验 $checked 条'}';
  }

  // -------------------- 二维码文本 --------------------

  /// 生成当前配置的二维码文本。
  String toQrText() {
    final sb = StringBuffer();
    sb.writeln('$kQrMagic$kQrFormatVersion');
    sb.writeln('SVC=${_escape(_serviceUuid)}');
    sb.writeln('WR=${_escape(_writeUuid)}');
    sb.writeln('NTF=${_escape(_notifyUuid)}');
    for (final c in _commands) {
      sb.writeln('CMD=${_cmdToQrSegment(c)}');
    }
    return sb.toString().trimRight();
  }

  String _cmdToQrSegment(SendCommand c) => [
        c.format.id,
        _escape(c.text),
        c.checkSuccess ? '1' : '0',
        _escape(c.successText),
        c.checkFail ? '1' : '0',
        _escape(c.failText),
        c.timeoutMs.toString(),
        c.nextDelayMs.toString(),
        // v2 新增的第 9 段：指令名称（可为空，空就是 `...|100|100|`）
        _escape(c.name),
      ].join('|');

  /// 二维码文本里的转义：`\` → `\\`，`|` → `\|`，换行 → `\n`。
  static String _escape(String raw) => raw
      .replaceAll('\\', r'\\')
      .replaceAll('|', r'\|')
      .replaceAll('\r\n', r'\n')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\n');

  static String _unescape(String raw) {
    final sb = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (ch != '\\' || i == raw.length - 1) {
        sb.write(ch);
        continue;
      }
      final next = raw[++i];
      switch (next) {
        case 'n':
          sb.write('\n');
          break;
        case '|':
          sb.write('|');
          break;
        case '\\':
          sb.write('\\');
          break;
        default:
          sb.write(next);
      }
    }
    return sb.toString();
  }

  /// 按未转义的 `|` 切分（`\|` 不切）。
  static List<String> _splitSegment(String raw) {
    final out = <String>[];
    final sb = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (ch == '\\' && i < raw.length - 1) {
        sb.write(ch);
        sb.write(raw[++i]);
        continue;
      }
      if (ch == '|') {
        out.add(sb.toString());
        sb.clear();
        continue;
      }
      sb.write(ch);
    }
    out.add(sb.toString());
    return out;
  }

  /// 解析二维码文本（静态，不依赖实例，便于扫码页先解析再确认）。
  static QrParseResult parseQrText(String raw) {
    final lines = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (lines.isEmpty) {
      return QrParseResult(ok: false, message: '二维码内容为空');
    }
    final head = lines.first.toUpperCase();
    if (!head.startsWith(kQrMagic)) {
      return QrParseResult(
        ok: false,
        message: '这不是本工具的配置二维码（应以 $kQrMagic 开头）',
      );
    }
    final verText = head.substring(kQrMagic.length);
    final version = int.tryParse(verText);
    if (version == null) {
      return QrParseResult(
        ok: false,
        message: '二维码版本号无法识别：$verText',
      );
    }
    if (version < 1) {
      return QrParseResult(ok: false, message: '二维码版本号非法：$version');
    }

    var svc = '';
    var wr = '';
    var ntf = '';
    final cmds = <SendCommand>[];
    var unknown = 0;
    var hasName = false;

    for (final line in lines.skip(1)) {
      final idx = line.indexOf('=');
      if (idx <= 0) {
        unknown++;
        continue;
      }
      final key = line.substring(0, idx).trim().toUpperCase();
      final value = line.substring(idx + 1);
      switch (key) {
        case 'SVC':
          svc = _unescape(value).trim();
          break;
        case 'WR':
          wr = _unescape(value).trim();
          break;
        case 'NTF':
          ntf = _unescape(value).trim();
          break;
        case 'CMD':
          final seg = _splitSegment(value);
          if (seg.length < 2) {
            unknown++;
            break;
          }
          String at(int i) => i < seg.length ? _unescape(seg[i]) : '';
          // 第 9 段（指令名称）是可选的：老码只有 8 段，读到就要，读不到就空
          if (seg.length >= 9) hasName = true;
          cmds.add(SendCommand(
            format: CmdFormat.fromName(at(0).trim().toLowerCase()),
            text: at(1),
            checkSuccess: at(2).trim() == '1',
            successText: at(3),
            checkFail: at(4).trim() == '1',
            failText: at(5),
            timeoutMs: int.tryParse(at(6).trim()) ?? kDefaultCmdTimeoutMs,
            nextDelayMs:
                int.tryParse(at(7).trim()) ?? kDefaultCmdNextDelayMs,
            // 第 9 段：指令名称（可选）
            name: at(8).trim(),
          ));
          break;
        default:
          unknown++;
      }
    }

    if (svc.isEmpty && wr.isEmpty && cmds.isEmpty) {
      return QrParseResult(
        ok: false,
        version: version,
        message: '二维码里没有可识别的配置项',
      );
    }

    // 版本号只用于"码比 App 新"的提示；8 段/9 段两种写法都按能读的字段导入
    final String msg = version > kQrFormatVersion
        ? '二维码版本 v$version 比本 App（v$kQrFormatVersion）新，'
            '已按能识别的字段导入'
        : '识别成功：${cmds.length} 条指令';
    return QrParseResult(
      ok: true,
      version: version,
      serviceUuid: svc,
      writeUuid: wr,
      notifyUuid: ntf,
      commands: cmds,
      unknownLines: unknown,
      hasNameField: hasName,
      message: msg,
    );
  }

  /// 应用二维码解析结果（覆盖当前配置）。
  void applyQr(QrParseResult r) {
    if (!r.ok) return;
    if (r.serviceUuid.isNotEmpty) _serviceUuid = r.serviceUuid;
    if (r.writeUuid.isNotEmpty) _writeUuid = r.writeUuid;
    if (r.notifyUuid.isNotEmpty) _notifyUuid = r.notifyUuid;
    if (r.commands.isNotEmpty) {
      _commands
        ..clear()
        ..addAll(r.commands);
    }
    A4Log.stage('📥 已导入配置二维码（v${r.version}，'
        '${r.commands.length} 条指令）');
    notifyListeners();
    unawaited(save());
  }

  // -------------------- 读写 --------------------

  File? _cacheFile;

  Future<File> _configFile() async {
    if (_cacheFile != null) return _cacheFile!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}${seriesId}SEND');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheFile = File('${dir.path}${Platform.pathSeparator}btparam.json');
    return _cacheFile!;
  }

  /// 读取上次的蓝牙参数（首次运行用默认值）。
  Future<void> load() async {
    if (_loaded) return;
    try {
      final f = await _configFile();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString());
        if (data is Map) {
          // 兼容更老的纯文本字段名
          _serviceUuid =
              (data['serviceUuid'] ?? _serviceUuid).toString().trim();
          _writeUuid = (data['writeUuid'] ?? _writeUuid).toString().trim();
          _notifyUuid = (data['notifyUuid'] ?? _notifyUuid).toString().trim();
          _genericName = (data['genericName'] ?? _genericName).toString();
          _genericMinRssi =
              (data['genericMinRssi'] as num?)?.toInt() ?? _genericMinRssi;
          _genericMaxCount =
              (data['genericMaxCount'] as num?)?.toInt() ?? _genericMaxCount;
          _voiceEnabled = data['voiceEnabled'] as bool? ?? _voiceEnabled;
          final list = data['commands'];
          if (list is List && list.isNotEmpty) {
            _commands
              ..clear()
              ..addAll(list
                  .whereType<Map>()
                  .map((e) => SendCommand.fromJson(e.cast<String, dynamic>())));
            if (_commands.isEmpty) _commands.add(SendCommand());
          }
          A4Log.stage('🎛️ [$seriesId] 蓝牙参数已恢复'
              '（${_commands.length} 条指令）');
        }
      }
    } catch (e) {
      A4Log.stage('⚠️ [$seriesId] 读取蓝牙参数失败（用默认值）: $e');
    }
    _loaded = true;
    notifyListeners();
  }

  /// 落盘（内部调用，不阻塞界面）。
  Future<void> save() async {
    try {
      final f = await _configFile();
      await f.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'app': 'BLE_Batch_Send',
          'series': seriesId,
          'qrFormatVersion': kQrFormatVersion,
          'savedAt': DateTime.now().toIso8601String(),
          'serviceUuid': _serviceUuid,
          'writeUuid': _writeUuid,
          'notifyUuid': _notifyUuid,
          'genericName': _genericName,
          'genericMinRssi': _genericMinRssi,
          'genericMaxCount': _genericMaxCount,
          'voiceEnabled': _voiceEnabled,
          'commands': _commands.map((c) => c.toJson()).toList(),
        }),
        flush: true,
      );
    } catch (e) {
      A4Log.stage('⚠️ 保存蓝牙参数失败: $e');
    }
  }
}
