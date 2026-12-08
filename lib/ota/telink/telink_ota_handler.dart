import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:a4_ota_demo/extension/int_array_extension.dart';
import 'package:a4_ota_demo/extension/log_extension.dart';
import 'package:a4_ota_demo/ota/constant/telink_ota_data_channel.dart';
import 'package:a4_ota_demo/ota/constant/telink_ota_data_type.dart';
import 'package:a4_ota_demo/ota/constant/telink_ota_request_code.dart';
import 'package:a4_ota_demo/ota/constant/telink_ota_response_code.dart';
import 'package:a4_ota_demo/ota/constant/telink_ota_seg_type.dart';

import '../base/base_ota_callback.dart';
import '../base/base_ota_handler.dart';
import '../constant/telink_status.dart';
import 'boot_ota_packet_parser.dart';

/// TeLink OTA Handler Base Class
///
/// This abstract class provides the foundation for handling TeLink BLE OTA operations.
/// It defines the complete OTA flow and provides callback mechanisms for status updates.
final class TeLinkOtaHandler implements BaseOtaHandler {
  final _OTA_SERVICE = "00010203-0405-0607-0809-0a0b0c0d1913";
  final _OTA_CHARACTERISTIC = "00010203-0405-0607-0809-0a0b0c0d2b15";

  //final OTA_SERVICE = "";

  //需要读取的current fw desc 长度为64
  final _CUR_FW_DESC_LEN = 64;
  final _TOTAL_FW_DESC_LEN = 4080;
  // 设备端在校验 Total FW Descriptor / 切核等阶段可能超过 5s 无回包，
  // 若这里直接结束 OTA 流程会导致后续 0x44 回包被忽略并触发设备端 0x81/0x0D 超时。
  final _CHECK_TIME_OUT_SECOND = 10;

  //MTU大小
  //当前app 连上固件之后request之后的mtu
  int _mtuSize = 256;

  //已经与固件协商的mtu
  int _negatedSize = 256;

  //发送间隔
  int _handshakeIntv = 20;

  // 当前包序号
  int _currentPackageIndex = 0;
  int _currentSendNum = 0;
  Map<int, int> _curDataOffsetAndSendNumMap = {};

  //当前固件已接收到的包偏移量
  int _currentReceivedOffset = 0;

  //当前版本
  String _currentVersion = '';

  //旧版本
  String _oldVersion = '';

  //新版本
  String _newVersion = '';

  //OTA数据
  ByteData _otaData = ByteData(0);

  int? _currentFwIndex;

  //结束之后不再接收其他指令
  bool _isOtaSuccess = false;

  /// 与 Telink 原厂 `isOTAProcess` 一致：仅在用户触发 `startOta` 后为 true，
  /// 防止连接后尚未正式进入 OTA 流程时误响应 0x46/0x47/0x48 导致异常。
  bool _isOtaProcess = false;

  //检查数据接收超时
  Timer? _checkTimeoutTimer;

  BluetoothDevice? _currentBluetoothDevice;

  BluetoothCharacteristic? _otaWriteBluetoothCharacteristic;
  BluetoothCharacteristic? _otaNotifyBluetoothCharacteristic;
  StreamSubscription? _otaNotifyBluetoothCharacteristicStreamSubscription;

  BootOtaPacketParser _bootOtaPacketParser = BootOtaPacketParser();

  BaseOtaCallback? _otaCallback;

  /**
   * telink 的其他三个
   * serviceID
   *
   *     public static final UUID OTA_SERVICE_UUID = UUID.fromString("00010203-0405-0607-0809-0a0b0c0d1913");

      public static final UUID OTA_CHARACTERISTIC_UUID = UUID.fromString("00010203-0405-0607-0809-0a0b0c0d2b15");

      public static final UUID CFG_DESCRIPTOR_UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
   *
   */

  TeLinkOtaHandler(BluetoothDevice currentBluetoothDevice) {
    this._currentBluetoothDevice = currentBluetoothDevice;
    this._mtuSize = currentBluetoothDevice.mtuNow;
    _loadServiceAndCharacteristic();
  }

  @override
  void cancelOta() {
    _isOtaProcess = false;
  }

  @override
  void init(ByteData otaData, String currentFWVersion) {
    this._otaData = otaData;
    this._oldVersion = currentFWVersion;
    printX(
        'TeLink OTA init: bin=${otaData.lengthInBytes}B, device FW ref=$_oldVersion');
    if (_otaData.lengthInBytes > _TOTAL_FW_DESC_LEN) {
      //final totalFwDescs = _otaData.buffer.asUint8List(0, _TOTAL_FW_DESC_LEN);
      final totalFwDescs = _otaData.buffer.asUint8List(0); //必须丢整个bin文件的所有数据去解析
      // _totalFwDescriptors = parseTotalFwDescriptors(totalFwDescs);
      _bootOtaPacketParser.setData(totalFwDescs);

      printX("_totalFwDescriptors ${_bootOtaPacketParser}");
      //printX("_totalFwDescriptors ${_totalFwDescriptors}");
    }
  }

  @override
  void pauseOta() {}

  @override
  void release() {
    _otaNotifyBluetoothCharacteristicStreamSubscription?.cancel();
    _curDataOffsetAndSendNumMap.clear();
    _cancelCheckTimeoutTimer();
    _isOtaProcess = false;
  }

  @override
  void resumeOta() {}

  @override
  void startOta({int startIndex = 0}) {
    _isOtaSuccess = false;
    _currentFwIndex = null;
    _currentSendNum = 0;
    _curDataOffsetAndSendNumMap.clear();
    _isOtaProcess = true;
    _sendVersionRequest();
  }

  @override
  void stopOta() {
    _isOtaProcess = false;
  }

  @override
  void addCallback(BaseOtaCallback callback) {
    _otaCallback = callback;
  }

  @override
  void removeCallback(BaseOtaCallback callback) {
    _otaCallback = null;
  }

  //获取抽象类中的callback
  @override
  BaseOtaCallback? get callback => null;

  //设置抽象类中的callback
  @override
  set callback(BaseOtaCallback? value) {}

  @override
  void handleDataWhenReceived(List<int> receivedData) {
    _handleDataWhenReceived(receivedData);
  }

  void _loadServiceAndCharacteristic() {
    _otaWriteBluetoothCharacteristic =
        _getCharacteristic(_OTA_SERVICE, _OTA_CHARACTERISTIC);
    if (_otaWriteBluetoothCharacteristic != null) {
      _otaWriteBluetoothCharacteristic?.setNotifyValue(true);
      // 保存订阅到变量，以便在 release() 时正确取消
      _otaNotifyBluetoothCharacteristicStreamSubscription =
          _otaWriteBluetoothCharacteristic?.onValueReceived.listen((value) {
        printX(
            "_otaWriteBluetoothCharacteristic notify values: ${value.toArrayHexString()}");
        _handleDataWhenReceived(value);
      });
    }
  }

  BluetoothCharacteristic? _getCharacteristic(
      String serviceId, String characteristicId) {
    final servicesList = _currentBluetoothDevice?.servicesList;
    printX("servicesList ${servicesList?.length}");
    final service = _currentBluetoothDevice?.servicesList
        .firstWhere((element) => element.uuid.toString() == serviceId);
    final characteristic = service?.characteristics
        .firstWhere((element) => element.uuid.toString() == characteristicId);
    return characteristic;
  }

  bool _writeBleCommand(List<int>? value) {
    if (_otaWriteBluetoothCharacteristic == null ||
        value == null ||
        value.isEmpty) {
      return false;
    }
    printX(
        "write OTA commands len: ${value.length}  hex: ${value.toArrayHexString()}");
    _otaWriteBluetoothCharacteristic?.write(value, withoutResponse: true);
    return true;
  }

  /// 0x01 - OPC_VERSION_REQ
  /// 与 Telink 原厂 `VersionRequestCommand` 一致：仅 opcode，无 payload；
  /// 版本校验由设备侧/业务侧处理，OTA 流程内有 VERSION_RSP 即可进入参数协商。
  void _sendVersionRequest() {
    printX("_sendVersionRequest (factory-aligned empty payload)");
    final commands =
        _generateOtaCommand(TeLinkOtaRequestCode.versionReq, params: null);
    _writeBleCommand(commands);
  }

  /// 0x02 - OPC_PARAM_NEGO_REQ
  /// APP->Device: APP sends the supported MTU size to device
  ///  /// step 2 参数协商
  void _sendParamNegotiationRequest(int mtuSize) {
    printX("_sendParamNegotiationRequest ${mtuSize}");
    //小端
    final mtuBytes = [
      mtuSize & 0xFF, // MTU size low byte
      (mtuSize >> 8), // MTU size high byte
    ];
    final commands = _generateOtaCommand(TeLinkOtaRequestCode.paramNegoReq,
        params: mtuBytes);
    _writeBleCommand(commands);
  }

  /// 0x03 - OPC_BREAK_INFO_REQ
  /// APP->Device: APP requests to get the breakpoint information on the device side
  ///  /// step 3 断点信息
  void _sendBreakInfoRequest() {
    printX("_sendBreakInfoRequest");

    final commands = _generateOtaCommand(TeLinkOtaRequestCode.breakInfoReq);
    _writeBleCommand(commands);
  }

  /// 0x04 - OPC_TOTAL_FW_DESCRIPTOR_NOTIFY
  /// APP->Device: APP sends the total firmware descriptors to device
  /// There is no need for interaction during the retransmission at the breakpoint
  ///  /// step 4  fw 描述信息notify
  void _sendTotalFwDescriptorNotify(List<int>? totalFwDescriptor) {
    printX("_sendTotalFwDescriptorNotify ${totalFwDescriptor?.length}");

    if (totalFwDescriptor == null || totalFwDescriptor.isEmpty == true) {
      return;
    }
    final dataPackLen = _negatedSize - 7;
    if (totalFwDescriptor.length <= dataPackLen) {
      final commands = _generateOtaCommand(
          TeLinkOtaRequestCode.totalFwDescriptorNotify,
          params: totalFwDescriptor);
      _writeBleCommand(commands);
    } else {
      final int totalFwDescPackCount =
          (totalFwDescriptor.length / dataPackLen).round();
      List<int> tempTotalFwDescList;
      int startIndex;
      int endIndex;
      bool isLastOne = false;

      TelinkOtaSegType segType;

      for (int i = 0; i < totalFwDescPackCount; i++) {
        startIndex = dataPackLen * i;
        endIndex = min(startIndex + dataPackLen, totalFwDescriptor.length);
        isLastOne = (endIndex == totalFwDescriptor.length);
        tempTotalFwDescList = totalFwDescriptor.sublist(startIndex, endIndex);
        if (isLastOne) {
          segType = TelinkOtaSegType.complete;
        } else {
          if (i == 0) {
            segType = TelinkOtaSegType.start;
          } else {
            segType = TelinkOtaSegType.continuing;
          }
        }
        _generateOtaCommand(TeLinkOtaRequestCode.totalFwDescriptorNotify,
            segType: segType, params: tempTotalFwDescList);
      }
    }
  }

  /// 0x05 - OPC_START_OTA_REQ
  /// APP->Device: APP sends start OTA request to device
  /// 5.发起ota
  void _sendStartOtaRequest() {
    printX("_sendStartOtaRequest ");

    final commands = _generateOtaCommand(TeLinkOtaRequestCode.startOtaReq);
    _writeBleCommand(commands);
  }

  /// 0x06 - OPC_CUR_FW_DESCRIPTOR_RSP
  /// APP->Device: To start the transmission of a certain firmware,
  /// the APP first sends current firmware descriptor to the device
  ///  6.当前fw 描述请求
  void _sendCurFwDescriptorResponse(List<int> fwDescriptor) {
    printX("_sendCurFwDescriptorResponse ${fwDescriptor.length} ");

    final commands = _generateOtaCommand(
        TeLinkOtaRequestCode.curFwDescriptorRsp,
        params: fwDescriptor);
    _writeBleCommand(commands);
  }

  /// 0x07 - OPC_CUR_FW_DATA_RSP
  /// APP->Device: App sends current firmware data to device
  ///  7.实际数据通信
  void _sendCurFwDataResponse(
    int offset,
    List<int> fwData, {
    TelinkOtaSegType segType = TelinkOtaSegType.complete,
    int segIndex = 0,
  }) {
    final int? cacheIndex = _curDataOffsetAndSendNumMap[offset];
    final int rightNowSendNum =
        (cacheIndex == null) ? _currentSendNum : cacheIndex;
    printX(
        "_sendCurFwDataResponse offset: ${offset} sendNum :${rightNowSendNum}  len :${fwData.length}");
    if (cacheIndex == null) {
      _curDataOffsetAndSendNumMap[offset] = _currentSendNum;

      _currentSendNum++;
    }
    if (_otaCallback != null) {
      double progress = offset / _otaData.lengthInBytes;
      _otaCallback?.onProgress(offset, _otaData.lengthInBytes, progress);
    }

    final commands = _generateOtaCommand(TeLinkOtaRequestCode.curFwDataRsp,
        segType: TelinkOtaSegType.complete,
        segIndex: segIndex,
        params: [
          rightNowSendNum,
          (rightNowSendNum >> 8),
          (rightNowSendNum >> 16),
          (rightNowSendNum >> 24),
          ...fwData
        ]);
    _writeBleCommand(commands);
  }

  /**
   * resetIndex 重设发送下标
   */
  void _sendOtaDataByInterval(int currentDataOffset, {int? resetCount}) {
    printX("_sendOtaDataByInterval currentDataOffset: $currentDataOffset");
    if (_currentFwIndex == null) {
      return;
    }

    _currentReceivedOffset = currentDataOffset;

    final realFwOtaDataPackLen =
        _negatedSize - 11; //前后数据包为7 byte+ send number 4 bytes

    FwDescriptors? fwDescriptors =
        _bootOtaPacketParser.fwDescriptors?[_currentFwIndex ?? 0];

    if (fwDescriptors == null) {
      return;
    }
    // 当前fw 的最后截止字节
    final curFwEndIndex = fwDescriptors.binStart + fwDescriptors.binSize;

    final repeatCount = resetCount ?? _handshakeIntv;

    int startOffset, endOffset, readLen;
    bool isLastOne;
    Uint8List fwData;
    for (int i = 0; i < repeatCount; i++) {
      //////
      startOffset = currentDataOffset + realFwOtaDataPackLen * i;
      //初始偏移量超过cur fw bin 最后的字节 ，则不处理
      if (startOffset > curFwEndIndex) {
        //
        printX("提前结束循环");
        return;
      }
      endOffset = (startOffset + realFwOtaDataPackLen);
      isLastOne = endOffset > curFwEndIndex;
//-----
      readLen =
          isLastOne ? (curFwEndIndex - startOffset) : realFwOtaDataPackLen;

      fwData = _otaData.buffer.asUint8List(startOffset, readLen);
      if (isLastOne) {
        printX("最后一包");
      }
      //need fix
      _sendCurFwDataResponse(startOffset, fwData,
          segType: isLastOne
              ? TelinkOtaSegType.complete
              : TelinkOtaSegType.continuing);

      printX(
          "_sendCurFwDataResponse startOffset: $startOffset readLen: ${readLen}  isLastOne: ${isLastOne}");
    }
  }

  /**
   * 收到固件上传的ota 成功之后 ，响应此命令
   * 0000-立即重启， 非 0 是延迟的重启时间(S)
   */
  void _responseDeviceSuccessAck() {
    printX("__responseDeviceSuccessAck");
    final commands = _generateOtaCommand(TeLinkOtaRequestCode.opcOtaTransEndAck,
        params: [0x00, 0x00]);
    _writeBleCommand(commands);
  }

  /**
   *主动退出ota 流程
   */

  void _endOtaTransMission(int reason) {
    printX("__responseDeviceSuccessAck");
    final commands =
        _generateOtaCommand(TeLinkOtaRequestCode.endOtaTransmission, params: [
      reason,
    ]);
    _writeBleCommand(commands);
  }

  /**
   * Generate OTA command
   * @param request - The request code
   * @param segType - The segment type
   * @param segIndex - The segment index
   * @param params - The parameters
   * @return The OTA command
   */
  List<int>? _generateOtaCommand(TeLinkOtaRequestCode request,
      {TelinkOtaSegType segType = TelinkOtaSegType.complete,
      int segIndex = 0,
      List<int>? params}) {
    int segTypeValue = segType.code;
    if (segType != TelinkOtaSegType.complete) {
      segTypeValue |= segIndex << 2;
    }
    final List<int> otaCommand = [
      TelinkOtaDataType.ota.code,
      TelinkOtaDataChannel.ble.code,
      0,
      0, //长度2个byte
      request.code,
      segTypeValue, // segTypeValue 2个byte
      (segTypeValue >> 8),
    ];
    if (params != null) {
      otaCommand.addAll(params);
    }
    final len = otaCommand.length;
    //长度为2个byte
    otaCommand[2] = len;
    otaCommand[3] = (len >> 8);
    return otaCommand;
  }

  void _handleDataWhenReceived(List<int> receivedData) {
    if (receivedData.length < 5) {
      return;
    }
    if (_isOtaSuccess) {
      return;
    }
    _initCheckTimeoutTimer();
    final dataType = TelinkOtaDataType.fromCode(receivedData[0]);
    final dataChannel = TelinkOtaDataChannel.fromCode(receivedData[1]);
    final dataLength = receivedData.getInt16(2);
    final responseCode = TeLinkOtaResponseCode.fromCode(receivedData[4]);
    if (dataType == null || dataChannel == null || responseCode == null) {
      return;
    }
    printX(
        "dataType: ${dataType} dataChannel: ${dataChannel} responseCode: ${responseCode}");
    final segTypeValue = receivedData.getInt16(5);
    // bit[0:1]: 分片类型 (0-完整包 1-开始 2-继续 3-结束)
    final segTypeCode = segTypeValue & 0x03; // 取低2位
    final segType = TelinkOtaSegType.fromCode(segTypeCode);

    // bit[2:15]: 包序列号 (从0开始递增)
    final segIndex = (segTypeValue >> 2) & 0x3FFF; // 取bit[2:15]，即右移2位后取14位

    printX("segType: ${segType} segIndex: ${segIndex}");

    if (dataType == TelinkOtaDataType.ota &&
        dataChannel == TelinkOtaDataChannel.ble) {
      final payload = receivedData.sublist(7); // 跳过前5个字节的头部信息

      switch (responseCode) {
        case TeLinkOtaResponseCode.versionRsp: //第一步
          // 原厂：当前 OTA 流程不解析比对版本号，收到合法 VERSION_RSP 即进入参数协商。
          if (!_isOtaProcess) break;
          if (payload.length >= 4) {
            _sendParamNegotiationRequest(this._mtuSize);
          }
          break;
        case TeLinkOtaResponseCode.startOtaRsp:
          /**
         * The device confirms that it is ready to receive data and responds to the APP's request.
         */
          //发起第六步
          if (payload.length == 1) {
            final isReady = (payload[0] == 0x00);
            if (isReady) {}
          }
          break;
        case TeLinkOtaResponseCode.paramNegoRsp: //第二步
          if (!_isOtaProcess) break;
          if (payload.length == 4) {
            // final mtuSize =   (payload[0]) + (payload[1] << 8);
            final mtuSize = payload.getInt16(0);
            //final handshakeIntv = (payload[2]) + (payload[3] << 8);
            final handshakeIntv =
                payload.getInt16(2); //payload[2]) + (payload[3] << 8);
            /**
             * Device sends the supported MTU size and handshake interval to APP.
             * MTU size: 0xFFFF means use the MTU size initialized by the APP.
             * Handshake intv: 0xFFFF means do not shake, APP keeps sending continuously.
             */
            /**
             * 若 Device 端回复的为 0xFFFF，则默认使用 APP 端支持的 mtu size
             */
            if (mtuSize == 0xFFFF) {
              this._negatedSize = this._mtuSize;
            } else {
              if (mtuSize > 0) {
                this._negatedSize = mtuSize;
              } else {
                this._negatedSize = this._mtuSize;
              }
            }
            this._handshakeIntv = handshakeIntv;
            //发起第三步
            _sendBreakInfoRequest();
          }
          break;
        case TeLinkOtaResponseCode.breakInfoRsp:
          if (!_isOtaProcess) break;
          if (payload.length == 5) {
            int lastBinIndex = (payload[0]);
            int lastRecvOffset = payload.getUint32(1);
            /**
             * Device sends the local breakpoint info to APP.
             * Index: The index of the last firmware upgrade.
             * Recv Offset: The receive offset of the last upgrade.
             */
            /**
             * Device 端如果不支持断点重传，或没有断点，则回复全 FF
             */
            if (lastBinIndex == 0xFF && lastRecvOffset == 0xFFFFFFFF) {
            } else {
              if (lastBinIndex < 0) {
                lastBinIndex = 0;
              }
              if (lastRecvOffset < 0) {
                lastRecvOffset = 0;
              }
              this._currentPackageIndex = lastBinIndex;
              this._currentReceivedOffset = lastRecvOffset;
            }
            //发起第四步，有断点信息则直接进行数据发送
            //------------need fix----------------
            _sendTotalFwDescriptorNotify(_bootOtaPacketParser
                .getTotalFwDescriptor()); //_totalFwDescriptors
          }
          break;
        case TeLinkOtaResponseCode.totalFwDescriptorRsp:
          /**
         * Device checks the total fw descriptros , and send the check result to APP.
         * If verify fail, send OPC_OTA_TRANS_END immediately.
         */
          //发起第五步
          if (!_isOtaProcess) break;
          if (payload.length == 1) {
            final isSuccess = (payload[0] == 0x00);
            if (isSuccess) {
              _sendStartOtaRequest();
            }
          }
          break;
        case TeLinkOtaResponseCode.curFwDescriptorReq: //为固件notify后app 发送
          /**
         * Device requests cur descriptor from APP.
         */
          if (!_isOtaProcess) break;
          if (payload.length == 4) {
            //final offset = (payload[0]) + (payload[1] << 8);
            final offset = payload.getUint32();
            //根据offset 读取bin文件的64个字节 即可
            final endCurrentFwDesc = offset + _CUR_FW_DESC_LEN;
            _currentFwIndex =
                (_currentFwIndex == null) ? 0 : (_currentFwIndex! + 1);

            _currentSendNum = 0;
            _curDataOffsetAndSendNumMap.clear();

            if (_otaData.lengthInBytes > endCurrentFwDesc) {
              final curFwDescriptor =
                  _otaData.buffer.asUint8List(offset, _CUR_FW_DESC_LEN);
              printX("curFwDescriptor: ${curFwDescriptor.toArrayHexString()}");
              _sendCurFwDescriptorResponse(curFwDescriptor);
            }
          }
          break;
        case TeLinkOtaResponseCode.curFwDataReq: //
          /**
         * Device requests data from APP, Carrying the number of the received number
         */
          //_sendCurFwDataResponse(fwData) //发送实际的ota数据,需要根据interval来发送
          if (!_isOtaProcess) break;
          if (payload.length == 4) {
            // final currentDataIndex = (payload[0]) +
            //     (payload[1] << 8) +
            //     (payload[2] << 16) +
            //     (payload[3] << 24);
            final currentDataIndex = payload.getUint32();
            printX("curFwDataReq offset: ${currentDataIndex} ");
            _sendOtaDataByInterval(currentDataIndex);
          }
          break;
        case TeLinkOtaResponseCode.syncLoss: //固件返回 超时失败
          /**
         * The device detects that the number of the received data is inconsistent
         * with the expected number and initiates a packet loss event.
         */
          if (!_isOtaProcess) break;
          if (payload.length == 8) {
            final offset = payload.getUint32();
            final expectNumber = payload.getUint32(4);
            printX("syncLoss offset: ${offset} expectNumber:${expectNumber}");
            // 原厂：sendNumber = expectNumber 后从 offset 续传；不可把 expectNumber 当作 handshake 突发包个数。
            _currentSendNum = expectNumber;
            _curDataOffsetAndSendNumMap.remove(offset);
            _sendOtaDataByInterval(offset);
          }
          break;
        case TeLinkOtaResponseCode.otaTransEnd: //固件返回ota 成功
          /**
         * Either side: The OTA transmission ends, carrying the reason for termination.
         */
          if (payload.length == 1) {
            //0000-立即重启， 非 0 是延迟的重启时间(S)
            // final delayTime = (payload[0] << 8) + payload[1];
            // final delayTime = payload.getInt16();
            final reason = payload[0];
            TeLinkStatus? result = TeLinkStatus.fromCode(reason);
            printX("ota result ${result}");
            switch (result) {
              case TeLinkStatus.success:
                {
                  _cancelCheckTimeoutTimer();
                  _responseDeviceSuccessAck();
                  _isOtaSuccess = true;
                  _isOtaProcess = false;
                  if (_otaCallback != null) {
                    _otaCallback?.onProgress(
                        _otaData.lengthInBytes, _otaData.lengthInBytes, 1);
                    _otaCallback?.onSuccess();
                  }
                }
                break;
              default:
                {
                  _isOtaProcess = false;
                  if (_otaCallback != null && result != null) {
                    _otaCallback?.onError(result);
                  }
                }
                break;
            }
          }
          break;
      }
    }
  }

  void _initCheckTimeoutTimer() {
    _cancelCheckTimeoutTimer();
    _checkTimeoutTimer = Timer(Duration(seconds: _CHECK_TIME_OUT_SECOND), () {
      // 对齐原厂思路：超时作为错误回调，但不在此处强制关闭 OTA 流程门禁，
      // 避免设备端“迟到回包”到达后无法继续推进（例如 0x44 -> 0x05）。
      _otaCallback?.onTimeoutError();
    });
  }

  void _cancelCheckTimeoutTimer() {
    _checkTimeoutTimer?.cancel();
  }
}
