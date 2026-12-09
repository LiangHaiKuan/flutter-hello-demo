# SN 烧录（蓝牙 SM 码烧录）

从 `main`（设备工具基座）拉出的分支，专门做 **SN 码烧录**。

一条链路：

```
选系列 → 选烧录方法 → 搜蓝牙 → 连上 → 拼包下发 → 等回包 → 成功补结束指令 → 断开 → 回搜索页
```

不含 OTA、不含批量下发指令，只做烧录。

分支：`蓝牙sm码烧录`。仓库**不带 `android/` 目录**，安卓骨架由云端按当前 Flutter 版本生成。

---

## 一、楼层结构

| 楼层 | 内容 |
|---|---|
| 一楼 | 选系列：`自营系列` / `T11 系列` 可用；C3 / R4-5 / R4-7 / T15 显示「占坑待开发」 |
| 二楼 | 烧录首页（自营与 T11 内容一致）：① 三个烧录入口 ② 列配置 ③ 表格 ④ 烧录数据 ⑤ 服务和特征 ⑥ 高级（指令） |
| 三楼 | 蓝牙搜索：名称包含 + 信号下限 + 设备列表 + 连接 |
| 四楼 | 烧录界面：单个号码 / 表格（SN / HEX） |

两个可用系列**走同一套烧录流程**，只是卡片名字和配色不同（现场按型号认）。

## 二、三种烧录入口

| 入口 | 数据从哪来 | 怎么发 |
|---|---|---|
| 单个号码烧录 | 手工输入或相机扫码填一个 SN | 固定头 + SN 的 ASCII（自己拼包） |
| 表格烧录（SN） | 表格 **B 列**（默认）取 SM 码 | 固定头 + SN 的 ASCII（自己拼包） |
| 表格烧录（HEX） | 表格 **D 列**（默认）取整包 | 表格内容已组装好，原样下发 |

> 一张表格两套列配置，改列号不用重新导表（解析时整行都留着）。

## 三、烧录协议

```
发：FF 55 AA 10 F4 + ASCII(SN)
    SN 2603190102400001
 →  FF55AA10F432363033313930313032343030303031   （21 字节）

设备回成功：FF 55 AA 01 F4 01 FF 55 AA 00 2F
设备回失败：FF 55 AA 01 F4 00 FF 55 AA 00 2F
            ↑ 只差第 6 个字节（01 / 00）

成功后补发：FF 55 AA 02 90 01 00     然后立刻断开，回搜索页
```

**判定规则**：只比回包的**前 6 字节**（`FF55AA01F4` + `01/00`）。
设备分包回、只回短包都能立刻判出来，不用等 14 字节收全。

以上全部写在「⑥ 高级」里，默认值就是上表；改错了会烧不成功，所以默认折叠。

## 四、服务和特征（默认 Nordic UART）

| 项 | UUID |
|---|---|
| 服务 | `6e400001-b5a3-f393-e0a9-e50e24dcca9e` |
| RX（发送） | `6e400002-b5a3-f393-e0a9-e50e24dcca9e` |
| TX（通知） | `6e400003-b5a3-f393-e0a9-e50e24dcca9e` |

连接时是**严格匹配**：配了 UUID 就按它找，找不到直接报「无法找到该服务和特征」，
不会偷偷用别的特征发数据。

## 五、表格约定

- CSV，**首行当表头跳过**，空行跳过，只按逗号切（和生产表格一致，不支持引号内逗号）；
- 列从 A 开始算，默认 `SM 码 = B 列`、`HEX = D 列`，界面上可改；
- 表头中文是 GBK 也能用：中文会乱码，但 B/D 列的数据是 ASCII，取列不受影响；
- 导入后会在应用目录复制一份（`SNBURN/last_table.csv`），原文件移走也不影响；
- 内置 6 行示例表格，装完就能点开看格式。

## 六、烧录记录

- 每烧成功一个码记一条（`SNBURN/history.json`，最多 5000 条）；
- 表格里已烧过的行**标灰 + 划掉**，点不了「烧录」；
- 删掉记录 = 这个码恢复可烧（换批次时很实用）；
- 支持「清空全部」。

## 七、目录

```
lib/
  main.dart                      入口（SN烧录）
  config/app_meta.dart           版本号 + 更新记录（发版两处一起改）
  series/
    series_profile.dart          系列档案（广播规则 / GATT 通道）
    series_registry.dart         系列列表（可用 / 占坑）
  ble/
    ble_link.dart                连接 + 通道 + 收发流
    ble_scan.dart                扫描 + 过滤（名称 / 信号）
    ble_permissions.dart         蓝牙权限
  burn/
    burn_config.dart             列号 / UUID / 指令 / 收发参数 + 落盘
    burn_protocol.dart           拼包 / 分包 / 回包判定（纯函数）
    burn_session.dart            一次烧录动作（发 → 判 → 补结束指令）
    burn_table.dart              CSV 解析 + 导入 + 行视图
    burn_history.dart            烧录记录
    burn_mode.dart               三种入口枚举
  ui/
    series_select_page.dart      一楼
    burn_method_page.dart        二楼
    burn_scan_page.dart          三楼
    single_burn_page.dart        四楼：单个号码
    table_burn_page.dart         四楼：表格（SN / HEX）
    burn_history_page.dart       烧录数据
    widgets/                     SectionCard / BurnCard / DeviceBar
  scan_input/                    扫码黑箱（相机扫码，单个号码烧录用）
ci/
  icon/ic_launcher_{48..192}.png 应用图标（SN / 烧录 两行两字）
  icon_candidates/9_SN烧录_蓝渐变.png  图标母版
  inject_android.py              签名 / R8 / ABI / 蓝牙+相机权限注入
  ble-release.jks                固定发布签名（别删，删了要重装）
```

## 八、云编译 + 装机

| 步骤 | 做什么 |
|---|---|
| 1 | 推送到 `蓝牙sm码烧录` 分支 |
| 2 | GitHub → Actions → **Build SN Burn APK**（约 6~10 分钟） |
| 3 | 下载 Artifacts 里的 `sn-burn-release-apk`，解压得 `app-release.apk` |
| 4 | 把 APK 拖到 `2-安装APK.bat` 上安装 |
| 5 | 双击 `1-查看日志.bat` 看日志 |

包名 `com.lhk.sn_burn`，和「蓝牙批量下发指令」(`com.lhk.ble_batch_send`) 不同，**两个 App 可以共存**。

发版：`lib/config/app_meta.dart` 与 `pubspec.yaml` 的版本号两处一起改，`versionCode` 只加不减。
