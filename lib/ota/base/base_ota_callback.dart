import '../constant/telink_status.dart';

abstract class BaseOtaCallback {
  void onProgress(
    int sentCount,
    int totalCount,
    double progress,
  );

  void onSuccess();

  void onError(TeLinkStatus otaError);

  //app 接收固件数据上传超时
  void onTimeoutError();
}
