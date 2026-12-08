/// OTA Request Codes (OPC)
///
/// These codes define the different request operations that can be performed during OTA process
/// from APP to Device.
enum TeLinkOtaRequestCode {
  /// 0x01 - OPC_VERSION_REQ
  /// APP->Device: App sends firmware version to device
  versionReq(0x01, 'Version Request'),

  /// 0x02 - OPC_PARAM_NEGO_REQ
  /// APP->Device: APP sends the supported MTU size to device
  paramNegoReq(0x02, 'Parameter Negotiation Request'),

  /// 0x03 - OPC_BREAK_INFO_REQ
  /// APP->Device: APP requests to get the breakpoint information on the device side
  breakInfoReq(0x03, 'Breakpoint Information Request'),

  /// 0x04 - OPC_TOTAL_FW_DESCRIPTOR_NOTIFY
  /// APP->Device: APP sends the total firmware descriptors to device
  /// There is no need for interaction during the retransmission at the breakpoint
  totalFwDescriptorNotify(0x04, 'Total Firmware Descriptor Notify'),

  /// 0x05 - OPC_START_OTA_REQ
  /// APP->Device: APP sends start OTA request to device
  startOtaReq(0x05, 'Start OTA Request'),

  /// 0x06 - OPC_CUR_FW_DESCRIPTOR_RSP
  /// APP->Device: To start the transmission of a certain firmware,
  /// the APP first sends current firmware descriptor to the device
  curFwDescriptorRsp(0x06, 'Current Firmware Descriptor Response'),

  /// 0x07 - OPC_CUR_FW_DATA_RSP
  /// APP->Device: App sends current firmware data to device
  curFwDataRsp(0x07, 'Current Firmware Data Response'),
  opcOtaTransEndAck(0x08, 'OPC_OTA_TRANS_END_ACK'),
  /**
   * Either side
      The OTA transmission ends, carrying thereason fortermination.
   */
  endOtaTransmission(0x81, 'OPC_OTA_TRANS_END');

  /// The raw operation code value
  final int code;

  /// Human-readable description of the operation
  final String description;

  const TeLinkOtaRequestCode(this.code, this.description);

  /// Get TeLinkOtaRequestCode from raw code value
  static TeLinkOtaRequestCode? fromCode(int code) {
    for (final opCode in TeLinkOtaRequestCode.values) {
      if (opCode.code == code) {
        return opCode;
      }
    }
    return null;
  }

  @override
  String toString() =>
      'TeLinkOtaRequestCode.$name (0x${code.toRadixString(16).toUpperCase().padLeft(2, '0')}): $description';
}
