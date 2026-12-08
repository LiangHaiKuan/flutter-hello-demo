// ignore: slash_for_doc_comments
/**
 * 数据类型
 * 01：OTA 包 02：KEY ...
手机 APP 可支持 OTA、KEY 调整、灯效调整等其他功能，因此这里划分了不
同的包类型，客户可自行定义
 */
enum TelinkOtaDataType {
  ota(0x01, 'ota'),

  key(0x02, 'key');

  /// The raw operation code value
  final int code;

  /// Human-readable description of the operation
  final String description;

  const TelinkOtaDataType(this.code, this.description);

  static TelinkOtaDataType? fromCode(int code) {
    for (final opCode in TelinkOtaDataType.values) {
      if (opCode.code == code) {
        return opCode;
      }
    }
    return null;
  }
}
