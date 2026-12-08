# 设备工具基座（main = 底座）

这是所有设备工具的**底座**，不打具体业务。盖楼方式：

```
一楼大堂  lib/ui/series_select_page.dart
          └─ 选系列（A4 / T11 / C3 / R4-5 / R4-7 / T15 / 通用）
                 │
                 ▼
房间      lib/ui/series_workbench_page.dart   ← 每个系列进来都是这三层
          ├─ ① 扫码输入   ← 确定的，黑箱（lib/scan_input）
          ├─ ② 蓝牙连接   ← 确定的，统一走 lib/ble（按各系列广播规则找人）
          └─ ③ 业务区     ← 待装修，入口在 lib/ui/series_panel_registry.dart
```

**底座只做三件确定的事：选系列、输入码、连蓝牙。**
各系列「连上之后干什么」全部留给 ③ 号容器，装一个系列不影响别的系列。

---

## 一、代码地图

| 目录 / 文件 | 职责 | 什么时候需要改 |
|---|---|---|
| `lib/series/series_profile.dart` | 系列模型：广播匹配规则、连接协议 | 需要新匹配方式时（加一个 `BleMatchRule` 子类） |
| `lib/series/series_registry.dart` | **系列清单**（一楼展示什么） | 增删系列、改某系列的广播过滤 → 只改这里 |
| `lib/ble/ble_scan.dart` | 扫描 + 按系列规则过滤广播包 | 基本不用改 |
| `lib/ble/ble_link.dart` | 统一连接：连上 → 发现服务 → 建读写通道 | 基本不用改 |
| `lib/ble/ble_permissions.dart` | 蓝牙/定位权限申请 | 基本不用改 |
| `lib/scan_input/` | 扫码输入黑箱（相机、黑白名单、配置持久化） | 扫码规则要动时才看 |
| `lib/ui/series_select_page.dart` | 一楼：选系列 | 换个长相时 |
| `lib/ui/series_workbench_page.dart` | 房间：① ② ③ 三层壳子 | 加公共容器时 |
| `lib/ui/series_panel_registry.dart` | **★ 装修入口（各系列业务）** | 每次开发业务都改这里 |

---

## 二、加一个新系列（3 步，其它文件不用动）

在 `lib/series/series_registry.dart` 的 `kSeriesList` 里加一条：

```dart
SeriesProfile(
  id: 'X9',                              // 英文/数字，日志和记录目录用
  displayName: 'X9 系列',
  description: 'X9 · 扫码输入 SM 码',
  icon: Icons.sensors,
  accent: Color(0xFF2E7D32),
  codeMode: SeriesCodeMode.namePrefixWithTail,  // 码怎么变成设备
  defaultRule: NamePrefixRule('X9-'),           // 手动扫描时怎么认设备
  smPrefix: 'C2010B',                           // SM 码前缀（归一化尾号用）
  bleNamePrefix: 'X9-',                         // 蓝牙名前缀
),
```

扫完码就能按规则找人，连上就有读写通道 —— **业务区此时还是「待装修」占位**。

`codeMode` 四种：

| codeMode | 含义 | 典型系列 |
|---|---|---|
| `noCode` | 不用码，扫描列表人工勾选 | 通用系列 |
| `codeInBroadcast` | 码藏在广播包（manufacturerData）里 | 自营 SN 码系列 |
| `namePrefixWithTail` | 蓝牙名 = 固定前缀 + 码的尾号 | T11（`InnAIO-`） |
| `nameIsCode` | 蓝牙名就是码本身 | C3 工牌 |

---

## 三、给某个系列装修业务区（1 步）

只改 `lib/ui/series_panel_registry.dart`：

```dart
Widget? buildSeriesPanel(BuildContext context, SeriesSession session) {
  switch (session.profile.id) {
    case 'A4':
      return const A4OtaPanel();     // 你自己的界面
    default:
      return null;                   // null = 显示「待装修」占位
  }
}
```

`SeriesSession` 里能拿到：

| 字段 | 内容 |
|---|---|
| `session.profile` | 本系列档案（id / 协议参数 / 匹配规则） |
| `session.codes` | ① 扫码输入返回的码，一行一个 |
| `session.link` | ② 建好的蓝牙通道 |

发数据 / 收数据：

```dart
// 发
await session.link.write([0xFF, 0x55, 0xAA, 0x05, 0x93]);
// 收（已按包吐出，拼帧自己处理）
session.link.inbound.listen((bytes) {
  debugPrint('收到 ${bytes.length} 字节');
});
// 状态
session.link.isReady        // 通道是否可用
session.link.statusText     // 已连接 / 未连接 …
```

连上之后走哪套 GATT 通道由 `SeriesProtocol` 决定（默认全线 NUS 串口
`6e400001/2/3`），真有差异时改 `SeriesProfile.protocol` 即可。

---

## 四、当前状态（哪些是确定件、哪些是占位）

| 项 | 状态 |
|---|---|
| 一楼选系列 | ✅ 完成 |
| ① 扫码输入（相机 / 黑白名单 / 配置持久化） | ✅ 完成，直接可用 |
| ② 蓝牙扫描 + 按系列广播过滤 | ✅ 完成（各系列规则见 `series_registry.dart`） |
| ② 连接 + 服务发现 + 读写通道 | ✅ 完成（协议统一 NUS，MTU 247） |
| ③ 业务区 | ⬜ 空占位，等一个个装 |

**待补**：各系列 `defaultRule` 现在是「按蓝牙名关键字」的占位，
抓一台真实广播包后换成更准的规则（`BroadcastContainsRule` / `BroadcastServiceRule`），
位置都在 `series_registry.dart`，注释里标了 TODO。

---

## 五、编译出包（本机不用装 Flutter）

推 `main` → GitHub Actions 自动跑：

| 步骤 | 说明 |
|---|---|
| `flutter create` | 现场生成 android 工程（仓库不带 android/） |
| `ci/inject_android.py` | 注入固定签名 + R8 + ABI 过滤（arm/arm64，去掉 x86）+ **蓝牙权限** |
| `flutter build apk --release` | release 通用包，体积 ≈ 50MB |

产物：Actions → 最新绿勾 → Artifacts → `device-base-release-apk`。
本机想装手机看日志，用仓库里的 `1-查看日志.bat` / `2-安装APK.bat`。
