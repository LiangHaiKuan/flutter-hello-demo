// ignore: slash_for_doc_comments
/**
 * 数据通道
数据的传输通道：1-UART；2-SPP；3-ATT；4-BLE..
 */
enum TelinkOtaDataChannel {
  uart(0x01, 'UART'),
  spp(0x02, 'SPP'),
  att(0x03, 'ATT'),
  ble(0x04, 'BLE');

  /// The raw operation code value
  final int code;

  /// Human-readable description of the operation
  final String description;

  const TelinkOtaDataChannel(this.code, this.description);

  /// Get TelinkOtaDataChannel from raw code value
  static TelinkOtaDataChannel? fromCode(int code) {
    for (final opCode in TelinkOtaDataChannel.values) {
      if (opCode.code == code) {
        return opCode;
      }
    }
    return null;
  }
}
