import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'base_ota_callback.dart';

/**
 * 升级步骤：
 * 1.版本请求与检验

    2.参数协商

    3.断点信息

    4.fw 描述信息notify

    5.发起ota

    6.当前fw 描述请求

    7.实际数据通信
 */
abstract class BaseOtaHandler {
  @protected
  BaseOtaCallback? callback;

  void init(ByteData otaData, String currentFWVersion);

  void startOta({int startIndex = 0});

  void stopOta();

  void pauseOta();

  void resumeOta();

  void cancelOta();

  void release();

  void handleDataWhenReceived(List<int> receivedData);

  void addCallback(BaseOtaCallback callback) {
    this.callback = callback;
  }

  void removeCallback(BaseOtaCallback callback) {
    this.callback = null;
  }
}
