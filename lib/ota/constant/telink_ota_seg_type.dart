// ignore: slash_for_doc_comments
/**
 * 分片信息
0-完整包 1-开始 2-继续 3-结束
 */
enum TelinkOtaSegType {
  complete(0x00, '完整包'),
  start(0x01, '开始'),
  continuing(0x02, '继续'),
  end(0x03, '结束');

  /// The raw operation code value
  final int code;

  /// Human-readable description of the operation
  final String description;

  const TelinkOtaSegType(this.code, this.description);

  static TelinkOtaSegType? fromCode(int code) {
    for (final opCode in TelinkOtaSegType.values) {
      if (opCode.code == code) {
        return opCode;
      }
    }
    return null;
  }
}
