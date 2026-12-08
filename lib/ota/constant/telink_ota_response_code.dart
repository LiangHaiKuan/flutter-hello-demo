/// OTA Response Codes (OPC)
///
/// These codes define the different response operations that can be performed during OTA process
/// from Device to APP.
enum TeLinkOtaResponseCode {
  /// 0x41 - OPC_VERSION_RSP
  /// Device->APP: Device sends local version to APP, APP conducts version verification.
  /// 0xFFFFFFFF means APP do not need verification, direct upgrade.
  versionRsp(0x41, 'Version Response'),

  /// 0x42 - OPC_PARAM_NEGO_RSP
  /// Device->APP: Device sends the supported MTU size and handshake interval to APP.
  /// MTU size: 0xFFFF means use the MTU size initialized by the APP.
  /// Handshake intv: 0xFFFF means do not shake, APP keeps sending continuously.
  paramNegoRsp(0x42, 'Parameter Negotiation Response'),

  /// 0x43 - OPC_BREAK_INFO_RSP
  /// Device->APP: Device sends the local breakpoint info to APP.
  /// Index: The index of the last firmware upgrade.
  /// Recv Offset: The receive offset of the last upgrade.
  breakInfoRsp(0x43, 'Breakpoint Information Response'),

  /// 0x44 - OPC_TOTAL_FW_DESCRIPTOR_RSP
  /// Device->APP: Device checks the total firmware descriptors, and send the check result to APP.
  /// If verify fail, send OPC_OTA_TRANS_END immediately.
  totalFwDescriptorRsp(0x44, 'Total Firmware Descriptor Response'),

  /// 0x45 - OPC_START_OTA_RSP
  /// Device->APP: The device confirms that it is ready to receive data and responds to the APP's request.
  startOtaRsp(0x45, 'Start OTA Response'),

  /// 0x46 - OPC_CUR_FW_DESCRIPTOR_REQ
  /// Device->APP: Device requests current descriptor from APP.
  curFwDescriptorReq(0x46, 'Current Firmware Descriptor Request'),

  /// 0x47 - OPC_CUR_FW_DATA_REQ
  /// Device->APP: Device requests data from APP, carrying the number of the received number.
  curFwDataReq(0x47, 'Current Firmware Data Request'),

  /// 0x48 - OPC_SYNC_LOSS
  /// Device->APP: The device detects that the number of the received data is inconsistent 
  /// with the expected number and initiates a packet loss event.
  syncLoss(0x48, 'Sync Loss'),

  /// 0x81 - OPC_OTA_TRANS_END
  /// Either side: The OTA transmission ends, carrying the reason for termination.
  otaTransEnd(0x81, 'OTA Transmission End');

  /// The raw operation code value
  final int code;

  /// Human-readable description of the operation
  final String description;

  const TeLinkOtaResponseCode(this.code, this.description);

  /// Get TeLinkOtaResponseCode from raw code value
  static TeLinkOtaResponseCode? fromCode(int code) {
    for (final opCode in TeLinkOtaResponseCode.values) {
      if (opCode.code == code) {
        return opCode;
      }
    }
    return null;
  }

  @override
  String toString() =>
      'TeLinkOtaResponseCode.$name (0x${code.toRadixString(16).toUpperCase().padLeft(2, '0')}): $description';
}