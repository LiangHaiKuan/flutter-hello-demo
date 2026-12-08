# A4 系列批量 OTA 升级工具

从主项目 `xyrix_recorder_app` 提取 TeLink BLE OTA 协议层，封装成的**独立 Flutter 应用**。
用户输入多个设备 SN + 选择本地固件，即可**串行排队**对每台设备自动完成「扫描 → 连接 → 握手 → 传输 → 断开」。

---

## 一、适用范围

| 项 | 说明 |
|---|---|
| 支持设备 | A4 系列：**A4 / A4Pro / A4Plus / D1 / R4_6**（泰凌微芯片，纯 BLE OTA） |
| 不支持 | A5 / A5001（杰理芯片，需 WiFi+原生桥） |
| 固件来源 | 本地 `.bin` 文件（所有设备共用一份） |
| 工作模式 | 严格**串行**（BLE 同时只能连一台） |
| 已验证 | 扫描 / 连接 / TeLink 7 步握手 / 固件传输 全流程跑通 ✅ |

---

## 二、整体架构与数据流

```
┌─────────────────────────────────────────────────────────────┐
│  UI 层 (lib/ui/)                                            │
│  home_page ──输入SN+选固件──▶ queue_progress_page            │
│                  │                       │ 实时刷新          │
│                  ▼                       ▼                   │
│  队列层 (lib/queue/)                                         │
│  OtaQueueController ◀──串行调度──▶ QueueTask(可观察)         │
│         │ for each SN:                                       │
│         ▼                                                    │
│  连接编排层 (lib/ble/)                                       │
│  OtaRunner.runForSn(sn, firmware)                           │
│         │                                                    │
│         ├─① SnParser   从广播解析 SN                         │
│         ├─② 扫描目标 SN（命中拿 remoteId）                    │
│         ├─③ BluetoothDevice.fromId + connect                │
│         ├─④ discoverServices + MTU/优先级/PHY 优化           │
│         ├─⑤ TeLinkOtaHandler.init(firmware) + startOta      │
│         └─⑥ 等待 BaseOtaCallback 回调                        │
│                    │                                         │
│                    ▼                                         │
│  协议层 (lib/ota/)  ← 从主项目整体复用，零改动                │
│  TeLinkOtaHandler（7步握手/断点续传/超时）                    │
│  BootOtaPacketParser（固件 bin 解析）                         │
└─────────────────────────────────────────────────────────────┘
```

### 单台设备完整流程（OtaRunner.runForSn）

```
输入: sn, firmware(ByteData), listener
  │
  ├─① 扫描 (≤30s)
  │   stopScan + 取消旧监听（杜绝残留）
  │   startScan(lowLatency, 不传 timeout，自管 Timer)
  │   onScanResults → SnParser 解析 → 匹配 sn
  │   命中 → complete(remoteId) → 立即取消监听 + stopScan
  │   30s 未中 → 返回 null（标记失败，跳下一台）
  │
  ├─② 连接 (≤15s)
  │   ⚠️ 用 BluetoothDevice.fromId(remoteId) 构造全新对象
  │      （不复用扫描结果 device，避免状态污染）
  │   device.connectionState.listen + 跳过首个 disconnected 事件
  │   device.connect(timeout:15s, autoConnect:false)
  │   连上后立即取消监听（避免瞬时断开误判）
  │   MTU(512) + ConnectionPriority(high) + PHY(2M) 三项优化
  │
  ├─③ 发现服务
  │   device.discoverServices()
  │   日志列出所有 service（确认 ...1913 OTA Service 存在）
  │
  ├─④ 固件预检（诊断）
  │   解析 bin 头 20 字节: version/validSize/fwCount/totalSize
  │   若 validSize > binTotal → 明确告警（固件非法）
  │
  ├─⑤ TeLink OTA 握手 + 传输（协议层）
  │   init(firmware, '')  → parser.setData 解析固件
  │   startOta() 触发 7 步握手：
  │     0x01 版本请求 → 0x41 响应
  │     0x02 参数协商(MTU) → 0x42 响应
  │     0x03 断点信息 → 0x43 响应
  │     0x04 Total FW Descriptor Notify（固件描述符）
  │     0x05 Start OTA → 0x06 Cur FW Descriptor → 0x07 分片传输
  │   进度 onProgress → UI 刷新
  │
  ├─⑥ 等待结果
  │   onSuccess → 成功 | onError(status) → 失败 | onTimeoutError → 超时
  │   整体兜底 5min
  │
  └─⑦ 收尾
      handler.release() + device.disconnect()
      返回 OtaResult(success/progress/error/durationMs)
```

---

## 三、文件结构与职责

```
lib/
├── main.dart                          入口（26行）
│
├── extension/                         工具层
│   ├── int_array_extension.dart       ← 拷贝自主项目（toArrayHexString 等）
│   └── log_extension.dart             ← 等价签名重写（printX，让协议层零改动）
│
├── ota/                               ★ 协议层（拷贝自主项目，勿改！）
│   │   源: xyrix_recorder_app/lib/telecom/ble/telink/ota/
│   │   同步方法: 重新拷贝 + 替换 import 前缀
│   │
│   ├── telink/
│   │   ├── telink_ota_handler.dart    协议核心 707行：7步握手/分片/超时
│   │   └── boot_ota_packet_parser.dart 440行：固件 bin 解析
│   ├── base/                          handler/callback/status 抽象
│   └── constant/                      请求码/响应码/状态码/数据类型
│
├── ble/                               业务-连接层（自写）
│   ├── sn_parser.dart                 41行：广播 manufacturerData → SN（移植 BleDeviceUtil）
│   ├── ota_runner.dart                443行：★ 单台 OTA 全流程编排
│   └── ble_permissions.dart           48行：蓝牙开关+权限运行时申请
│
├── queue/                             业务-队列层（自写）
│   ├── queue_task.dart                89行：任务模型（ChangeNotifier，可观察）
│   └── ota_queue_controller.dart      165行：★ 串行队列状态机
│
└── ui/                                UI 层（自写）
    ├── home_page.dart                 358行：动态多输入框 + 选固件 + 启动
    └── queue_progress_page.dart       323行：实时进度列表 + 停止 + 汇总
```

**职责边界一句话**：
- `lib/ota/` = 协议层，**只管怎么传固件**，与业务无关，从主项目同步
- `lib/ble/ota_runner.dart` = **一台设备怎么连上+跑完 OTA**
- `lib/queue/ota_queue_controller.dart` = **多台设备怎么排队串行**
- `lib/ui/` = 用户怎么操作和看进度

---

## 四、运行

```bash
flutter pub get
flutter run                     # 真机运行（需开蓝牙+授权）
flutter build apk --debug       # 打包
flutter test                    # 跑单测（QueueTask 模型 + App 冒烟）
```

---

## 五、权限配置（已配好）

| 平台 | 文件 | 权限 |
|---|---|---|
| Android | `AndroidManifest.xml` | BLUETOOTH_SCAN/CONNECT(12+)、BLUETOOTH/ADMIN(11-)、ACCESS_FINE_LOCATION、uses-feature ble |
| iOS | `Info.plist` | NSBluetoothAlwaysUsage、NSBluetoothPeripheralUsage、NSLocationWhenInUseUsage |

运行时由 `lib/ble/ble_permissions.dart` 统一申请。

---

## 六、超时与容错配置

集中在 `lib/ble/ota_runner.dart` 顶部，可整体调参：

| 常量 | 默认值 | 含义 |
|---|---|---|
| `_scanTimeout` | 30s | 单台扫描目标 SN 的上限 |
| `_connectTimeout` | 15s | BLE 连接上限 |
| `_otaOverallTimeout` | 5min | 单台 OTA 整体兜底 |
| `_requestMtu` | 512 | 协商的 MTU 大小 |

容错规则：**单台失败不阻断队列**，记录原因后自动跳下一台；中途可「停止」（当前台自然跑完，不强制断开避免变砖）。

---

## 七、⚠️ 关键踩坑点（维护必读）

这几个 bug 是真机调试踩出来的，**改动时务必理解原因，不要回退**：

### 坑 1：固件数据必须连续拷贝（`home_page.dart`）
```dart
final bytes = Uint8List.fromList(result.files.single.bytes!);  // ← 必须 fromList
_firmware = ByteData.sublistView(bytes);
```
**原因**：`file_picker` 的 bytes 可能是带 offset 的 view。协议层用 `_otaData.buffer.asUint8List(0)`（绝对偏移）取数据，若不连续拷贝，会取到 buffer 错误位置 → parser 解析 validSize 失败 → 返回 null → OTA 报 0x0D 超时。主项目从 HTTP 下载所以没问题，本地文件必须 fromList。

### 坑 2：连接必须用 fromId 而非扫描结果（`ota_runner.dart`）
```dart
final device = BluetoothDevice.fromId(remoteId);  // ← 全新对象
```
**原因**：扫描结果 device 可能带 FBP 内部连接残留状态，直接 connect 会撞上「已连接」状态触发 `enforcing disconnect gap`。

### 坑 3：必须跳过首个 disconnected 事件（`ota_runner.dart` `_connect`）
```dart
if (isFirstEvent && state == disconnected && !done.isCompleted) {
  isFirstEvent = false; return;  // ← 跳过 BehaviorSubject 推送的初始状态
}
```
**原因**：`connectionState` 是 BehaviorSubject，订阅瞬间会立即推送当前状态。若设备残留 disconnected，会立刻误判为「连接失败」。

### 坑 4：扫描不能传 timeout 给 startScan（`ota_runner.dart` `_scanForSn`）
```dart
await FlutterBluePlus.startScan(continuousUpdates: true, ...);  // ← 不传 timeout
// 用独立的 Timer 看门狗控制超时
```
**原因**：`startScan(timeout:)` 的 await **不会阻塞到超时**，传了 timeout 后函数立即返回，紧接着的判断会把扫描立即掐断。

### 坑 5：扫描监听必须及时取消（`ota_runner.dart`）
命中/超时后立即 `_scanSub.cancel()` + `stopScan()`，否则 `onScanResults` 的累积结果会污染下一次匹配。

---

## 八、日志与排查

所有日志带 `[A4OTA]` 前缀，过滤命令：
```bash
adb logcat | grep A4OTA
```

正常流程**严格按序**出现这些日志：
```
开始扫描 SN=xxx
✅ 命中目标设备 SN=xxx (MAC=xxx)
扫描结束，结果: 命中 xxx
开始连接设备: MAC=xxx
跳过初始 disconnected 状态，等待真正连接结果   ← 防护生效标志
✅ 已连接: MAC=xxx
发现服务完成，共 N 个服务（含 ...1913）
固件预检: binTotal=... validSize=... fwCount=...
构造 TeLinkOtaHandler 并启动 OTA
OTA 已启动，等待协议回调...
（协议层日志: 7步握手 + 分片传输）
```

| 异常日志 | 含义 | 排查方向 |
|---|---|---|
| `扫描超时未发现 SN` | 目标设备没广播到 | 设备开机/在范围内/SN 正确 |
| 无 `跳过初始 disconnected` | 坑3防护失效 | 检查 `_connect` 的 isFirstEvent 逻辑 |
| `固件预检异常 validSize>binTotal` | 固件非法 | 确认固件文件正确 |
| `_sendTotalFwDescriptorNotify null` | parser 解析失败 | 检查坑1（固件是否连续拷贝） |
| `ota result timeout (0x0D)` | 设备侧总超时 | 握手某步没收到回包/固件问题 |

---

## 九、与主项目的同步

- 协议层 `lib/ota/` 与主项目 `xyrix_recorder_app/lib/telecom/ble/telink/ota/` **代码一致**（仅 import 路径不同）。
- 主项目 OTA 协议升级后，同步方法：
  ```bash
  # 1. 拷贝覆盖
  cp -r <主项目>/lib/telecom/ble/telink/ota/telink/*  lib/ota/telink/
  cp -r <主项目>/lib/telecom/ble/telink/ota/base/*     lib/ota/base/
  cp -r <主项目>/lib/telecom/ble/telink/ota/constant/* lib/ota/constant/
  # 2. 替换 import 前缀
  find lib/ota -name "*.dart" -exec sed -i '' \
    -e "s#package:xyrix_recorder_app/telecom/ble/telink/ota/#package:a4_ota_demo/ota/#g" \
    -e "s#package:xyrix_recorder_app/extension/#package:a4_ota_demo/extension/#g" {} +
  # 3. 注意保持 telink/ 子目录结构（handler/parser 在 lib/ota/telink/ 下，
  #    使 ../base/ ../constant/ 相对路径正确）
  ```
- `lib/extension/int_array_extension.dart` 同步自主项目；`log_extension.dart` 是等价重写，无需同步。

---

## 十、注意事项与已知限制

**升级前必须确认（注意事项）：**

1. **开机且电量充足**：所有待升级设备须处于开机状态且电量充足，避免升级中途因断电导致变砖。
2. **固件型号匹配**：固件须与设备型号一致（仅支持 A4 系列），错烧会变砖，App 无法拦截。
3. **物理范围**：所有设备须在手机蓝牙范围内（约 5m 内），否则该 SN 扫描超时。
4. **保持前台**：升级期间保持 App 前台、勿息屏（已开启 wakelock 屏幕常亮）；iOS 切后台会暂停蓝牙。

**已知限制：**

5. **不做版本校验**：不读设备当前固件版本，无「≤1.7.1 禁止升级」门禁。请人工确认避免降级。
6. **不支持并发**：BLE 限制决定同一时刻只能处理一台设备（串行队列）。
7. **无断点恢复**：队列停止后失败/跳过的不自动重试，需重新输入 SN。
