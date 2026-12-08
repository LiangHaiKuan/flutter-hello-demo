import 'dart:typed_data';
import 'package:a4_ota_demo/extension/int_array_extension.dart';
import 'package:a4_ota_demo/extension/log_extension.dart';

/// FW Group
/// 文件组的具体实现
class FwGroup {
  /// 此文件组内的 bin 的数量
  int binCount;

  /// bin 的类型列表 (01-MCU 02-N22 03-DSP ...)
  List<int> binType;

  /// bin 的版本列表，与 Bin Type 组合可以找到唯一的 bin 地址
  List<int> binVersion;

  /// 预留字段
  int rsv;

  FwGroup({
    this.binCount = 0,
    List<int>? binType,
    List<int>? binVersion,
    this.rsv = 0,
  })  : binType = binType ?? [],
        binVersion = binVersion ?? [];

  @override
  String toString() {
    return 'FwGroup{binCount: $binCount, binType: $binType, binVersion: $binVersion, rsv: $rsv}';
  }
}

/// FW Descriptors
/// 固件描述符
///
/// Bin Type: Word
///   Byte0: 当前bin的类型 (01-MCU 02-N22 03-DSP ...)
///   Byte1: 启动类型 (Flash启动、RRAM启动、RAM启动、直接跳转运行、保留等)
///   Byte2-Byte3: resv
/// Bin Version: Word - 当前bin的版本
/// Bin Start: Word - 当前bin的偏移地址
/// Bin size: Word - Cur FW Descriptor + Cur FW DATA + Total CRC
/// resv: Array - 16 Bytes
class FwDescriptors {
  /// bin 类型
  int binType;

  /// bin 版本
  int binVersion;

  /// bin 起始地址
  int binStart;

  /// bin 大小
  int binSize;

  /// 预留字段 (16 Bytes)
  Uint8List rsv;

  FwDescriptors({
    this.binType = 0,
    this.binVersion = 0,
    this.binStart = 0,
    this.binSize = 0,
    Uint8List? rsv,
  }) : rsv = rsv ?? Uint8List(16);

  @override
  String toString() {
    return 'FwDescriptors{binType: $binType, binVersion: $binVersion, binStart: $binStart, binSize: $binSize, rsv: ${rsv.toList().toArrayHexString()}}';
  }
}

/// Boot OTA Packet Parser
///
/// OTA 固件升级包解析器，用于解析固件数据并生成发送的数据包
final class BootOtaPacketParser {
  /// 总包数
  int _total = 0;

  /// 已发送的包数
  int _sentPuds = 0;

  /// 当前包索引
  int _index = 0;

  /// 固件数据
  Uint8List? _data;

  /// 当前进度 (0-100)
  int _progress = 0;

  /// PDU 长度（单个数据包大小）
  int _pduLength = 16;

  /// Total FW Descriptor 数据
  Uint8List? _totalFwDescriptor;

  /// 固件描述符列表
  List<FwDescriptors>? _fwDescriptors;

  /// 总 bin 大小
  int _totalBinSize = 0;

  /// 当前 bin 索引
  int _binIndex = -1;

  /// 固件偏移量
  int _firmwareOffset = 0;

  /// 设置固件数据
  ///
  /// [data] 完整的固件数据
  /// 返回 true 表示解析成功，false 表示解析失败
  bool setData(Uint8List data) {
    clear();
    _data = data;
    _index = 0;
    _binIndex = -1;
    _sentPuds = 0;
    return _parseTotalFwDesc();
  }

  /// 重置 PDU 长度
  ///
  /// [pduLength] 新的 PDU 长度
  void resetPduLen(int pduLength) {
    _pduLength = pduLength;
    _total = (_totalBinSize + pduLength - 1) ~/ pduLength;
  }

  /// 解析 Total FW Descriptors
  ///
  /// Total FW Descriptors 结构：
  /// - Version (Word): Total FW Descriptors 的版本号
  /// - Valid Size (Word): Total FW Descriptors 的实际有效 size
  /// - FW Count (Word): 描述的固件数量
  /// - Total Size (Word): 脚本生成的 APP FW 的 total size
  /// - FW Group count (Word): 文件组的数量
  /// - FW Group List (Array): 文件组的具体内容
  /// - FW Descriptors List (Array): 固件描述符列表
  /// - Resv (Array): 16 Bytes 预留
  /// - CRC (Array): 32 Bytes CRC 校验
  bool _parseTotalFwDesc() {
    if (_data == null || _data!.length < 20) {
      return false;
    }

    int offset = 0;

    // 读取 version (4 bytes)
    final version = _data!.getUint32(offset, null, Endian.little);
    offset += 4;
    printX(
        'version: ${version.toRadixString(16).padLeft(8, '0').toUpperCase()}');

    // 读取 validSize (4 bytes)
    final validSize = _data!.getUint32(offset, null, Endian.little);
    offset += 4;
    if (validSize > _data!.length) {
      return false;
    }

    // 读取 fwCount (4 bytes)
    final fwCount = _data!.getUint32(offset, null, Endian.little);
    offset += 4;

    // 读取 totalSize (4 bytes)
    final totalSize = _data!.getUint32(offset, null, Endian.little);
    offset += 4;
    printX(
        'total size: ${totalSize.toRadixString(16).padLeft(8, '0').toUpperCase()}');

    // 读取 fwGroupCount (4 bytes)
    final fwGroupCount = _data!.getUint32(offset, null, Endian.little);
    offset += 4; // offset 20

    // 解析 FW Group List
    final fwGroups = <FwGroup>[];
    for (int i = 0; i < fwGroupCount; i++) {
      if (offset + 4 > _data!.length) {
        return false;
      }

      final fwG = FwGroup();
      fwG.binCount = _data!.getUint32(offset, null, Endian.little);
      offset += 4;

      fwG.binType = List<int>.filled(fwG.binCount, 0);
      fwG.binVersion = List<int>.filled(fwG.binCount, 0);

      for (int j = 0; j < fwG.binCount; j++) {
        if (offset + 8 > _data!.length) {
          return false;
        }
        fwG.binType[j] = _data!.getUint32(offset, null, Endian.little);
        offset += 4;
        fwG.binVersion[j] = _data!.getUint32(offset, null, Endian.little);
        offset += 4;
      }

      if (offset + 4 > _data!.length) {
        return false;
      }
      fwG.rsv = _data!.getUint32(offset, null, Endian.little);
      offset += 4;

      fwGroups.add(fwG);
      printX('fw group: $i -> $fwG');
    }

    // 解析 FW Descriptors List
    final fwDescriptors = <FwDescriptors>[];
    _totalBinSize = 0;

    for (int i = 0; i < fwCount; i++) {
      if (offset + 32 > _data!.length) {
        return false;
      }

      final fwD = FwDescriptors();
      fwD.binType = _data!.getUint32(offset, null, Endian.little);
      offset += 4;
      fwD.binVersion = _data!.getUint32(offset, null, Endian.little);
      offset += 4;
      fwD.binStart = _data!.getUint32(offset, null, Endian.little);
      offset += 4;
      fwD.binSize = _data!.getUint32(offset, null, Endian.little);
      offset += 4;

      fwD.rsv = Uint8List(16);
      fwD.rsv.setRange(0, 16, _data!, offset);
      offset += 16;

      fwDescriptors.add(fwD);
      _totalBinSize += fwD.binSize;
      printX('fw descriptors: $i -> $fwD');
    }

    _fwDescriptors = fwDescriptors;

    // 读取 reserved (16 bytes)
    if (offset + 16 > _data!.length) {
      return false;
    }
    final rsv = Uint8List(16);
    rsv.setRange(0, 16, _data!, offset);
    offset += 16;
    printX('rsv: ${rsv.toList().toArrayHexString()}');

    // 读取 CRC (32 bytes)
    if (offset + 32 > _data!.length) {
      return false;
    }
    final crc = Uint8List(32);
    crc.setRange(0, 32, _data!, offset);
    offset += 32;
    printX('crc: ${crc.toList().toArrayHexString()}');

    // 保存 Total FW Descriptor
    _totalFwDescriptor = Uint8List(validSize);
    _totalFwDescriptor!.setRange(0, validSize, _data!);

    printX(
        'parse complete: validSize=$validSize offset=$offset totalBinSize=$_totalBinSize');

    return true;
  }

  /// 获取 Current FW Descriptor
  ///
  /// Current FW Descriptor 结构（64 bytes）：
  /// - PID (Word): 全F时默认跳过
  /// - VID (Word): 全F时默认跳过
  /// - 启动地址 (Word): 此固件实际的启动地址
  /// - Feature Map (Array): 8 Bytes 支持的 feature
  /// - Resv (Array): 12 Bytes
  /// - CRC (Array): 32 Bytes CRC
  ///
  /// [offset] 当前固件描述符在数据中的偏移量
  /// 返回 64 字节的当前固件描述符数据，失败返回 null
  Uint8List? getCurFWDescriptor(int offset) {
    const int len = 64; // pid + vid + boot_adr + feature_map + rsv + crc

    if (_data == null || _data!.length < offset + len) {
      printX(
          'getCurFWDescriptor, dataLen=${_data?.length ?? 0}, offset=$offset, len=$len');
      return null;
    }

    final d = Uint8List(len);
    d.setRange(0, len, _data!, offset);
    return d;
  }

  /// 获取 Total FW Descriptor
  ///
  /// 返回完整的 Total FW Descriptor 数据
  Uint8List? getTotalFwDescriptor() {
    return _totalFwDescriptor;
  }

  /// 切换到下一个固件
  ///
  /// 返回 true 表示还有下一个固件，false 表示已经是最后一个
  bool nextFirmware() {
    _index = 0;
    _binIndex += 1;
    printX('next firmware: binIndex = $_binIndex');
    return _fwDescriptors != null && _binIndex < _fwDescriptors!.length;
  }

  /// 重置包索引
  ///
  /// [index] 新的包索引
  void resetIndex(int index) {
    printX('resetIndex: $_index => $index');
    final loss = _index - index;
    _sentPuds -= loss;
    _index = index;
  }

  /// 重置固件偏移量
  ///
  /// [firmwareOffset] 新的固件偏移量
  void resetFirmwareOffset(int firmwareOffset) {
    printX('resetFirmwareOffset: $_firmwareOffset => $firmwareOffset');
    _firmwareOffset = firmwareOffset;
  }

  /// 获取下一个 PDU（Protocol Data Unit）数据包
  ///
  /// 返回格式：[4字节索引] + [实际数据]
  /// 返回 null 表示没有更多数据包
  Uint8List? getPdu() {
    if (_fwDescriptors == null ||
        _binIndex < 0 ||
        _binIndex >= _fwDescriptors!.length) {
      return null;
    }

    final descriptors = _fwDescriptors![_binIndex];
    final binStart = descriptors.binStart;
    final binSize = descriptors.binSize;
    final rest = (binSize + binStart) - _firmwareOffset;

    if (rest <= 0) {
      printX(
          'no other packet, firmwareOffset=$_firmwareOffset, binStart=$binStart, binSize=$binSize');
      return null;
    }

    final len = rest < _pduLength ? rest : _pduLength;

    // 创建数据包: 4字节索引 + 数据
    final data = ByteData(4 + len);

    // 写入索引 (little endian)
    data.setUint32(0, _index, Endian.little);

    // 写入数据
    final dataList = data.buffer.asUint8List();
    dataList.setRange(4, 4 + len, _data!, _firmwareOffset);

    printX(
        'get fw pdu: index = $_index, firmwareOffset = $_firmwareOffset, binIndex = $_binIndex, binStart = $binStart, binSize = $binSize, binOffsetMax = ${binStart + binSize}, len = $len');

    _index += 1;
    _firmwareOffset += len;
    _sentPuds += 1;

    return dataList;
  }

  /// 清除所有数据
  void clear() {
    _progress = 0;
    _total = 0;
    _index = 0;
    _data = null;
    _sentPuds = 0;
    _totalFwDescriptor = null;
    _fwDescriptors = null;
    _totalBinSize = 0;
    _binIndex = -1;
    _firmwareOffset = 0;
  }

  /// 更新进度
  ///
  /// 返回 true 表示进度有更新，false 表示进度未变化
  bool invalidateProgress() {
    final a = _sentPuds.toDouble();
    final b = _total.toDouble();

    printX('invalidate progress: $a -- $b');

    if (b <= 0) {
      return false;
    }

    int progress = ((a / b * 100)).floor();
    progress = progress > 100 ? 100 : progress;

    if (progress <= _progress) {
      return false;
    }

    _progress = progress;
    return true;
  }

  /// 获取当前进度 (0-100)
  int get progress => _progress;

  /// 获取当前包索引
  int get index => _index;

  /// 获取总包数
  int get total => _total;

  /// 获取已发送包数
  int get sentPuds => _sentPuds;

  /// 获取当前 bin 索引
  int get binIndex => _binIndex;

  /// 获取固件偏移量
  int get firmwareOffset => _firmwareOffset;

  /// 获取总 bin 大小
  int get totalBinSize => _totalBinSize;

  /// 获取固件描述符列表
  List<FwDescriptors>? get fwDescriptors => _fwDescriptors;

  /// 获取 PDU 长度
  int get pduLength => _pduLength;
}
