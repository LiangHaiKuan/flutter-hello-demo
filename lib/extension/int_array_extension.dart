import 'dart:typed_data';

extension IntListExtension on List<int> {
  /**
   * 转换二进制
   */
  String toArrayHexString({String separator = " "}) {
    String tempChar = "";
    return this.map((int e) {
      tempChar = (e & 0xFF).toRadixString(16).toUpperCase().padLeft(2, "0");
      if (tempChar.length == 1) {
        tempChar = "0" + tempChar;
      }
      return tempChar;
    }).join(separator);
  }

  int getInt16([int start = 0, int? end, Endian endian = Endian.little]) {
    return ByteData.sublistView(
            Uint8List.fromList(this), start, end ?? start + 2)
        .getUint16(0, endian);
  }

  int getUint32([int start = 0, int? end, Endian endian = Endian.little]) {
    return ByteData.sublistView(
            Uint8List.fromList(this), start, end ?? start + 4)
        .getUint32(0, endian);
  }

  int getUint64([int start = 0, int? end, Endian endian = Endian.little]) {
    return ByteData.sublistView(
            Uint8List.fromList(this), start, end ?? start + 8)
        .getUint64(0, endian);
  }

  /// 读取 UInt16（根据指定字节序）
  int readUint16(int offset, Endian endian) {
    return getInt16(offset, offset + 2, endian);
  }

  /// 读取 UInt32（根据指定字节序）
  int readUint32(int offset, Endian endian) {
    return getUint32(offset, offset + 4, endian);
  }

  /// 读取 UInt48（根据指定字节序）
  int readUint48(int offset, Endian endian) {
    if (endian == Endian.little) {
      // 小端序：低32位 + 高16位
      final low32 = getUint32(offset, offset + 4, endian);
      final high16 = getInt16(offset + 4, offset + 6, endian);
      return low32 | (high16 << 32);
    } else {
      // 大端序：高16位 + 低32位
      final high16 = getInt16(offset, offset + 2, endian);
      final low32 = getUint32(offset + 2, offset + 6, endian);
      return (high16 << 32) | low32;
    }
  }
}
