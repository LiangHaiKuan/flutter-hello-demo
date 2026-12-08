import 'package:flutter/material.dart';

import 'series_profile.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 系列注册表 —— **新增/调整系列只改这一个文件**。
///
/// 一条记录 = 一楼大厅里的一张卡片。改完这里：
///   - 一楼自动多一个入口；
///   - 点进去自动有「扫码输入 + 蓝牙连接 + 业务区（待装修）」三件套；
///   - 广播过滤会用 [SeriesProfile.defaultRule] / [SeriesProfile.ruleForCode]；
///   - 连上之后的收发走 [SeriesProfile.protocol]（默认全线 NUS 串口）。
///
/// 各系列的 defaultRule 现在是「按名字认识设备」的占位实现，
/// 等把该系列真实广播包抓出来之后，把规则换成更准的那种即可：
///   `BroadcastContainsRule('AA BB CC')` / `BroadcastServiceRule('xxxx')` /
///   `NamePrefixRule('xxx-')` …
///
/// 顺序即一楼展示顺序，在用的排前面。
/// ═══════════════════════════════════════════════════════════════════
const List<SeriesProfile> kSeriesList = <SeriesProfile>[
  SeriesProfile(
    id: 'A4',
    displayName: '自营SN码系列',
    description: 'A4 / A4Pro / A4Plus / R4-6 / D1 · 扫码枪输入 SM 码',
    icon: Icons.qr_code_2,
    accent: Color(0xFF1976D2),
    codeMode: SeriesCodeMode.codeInBroadcast,
    // TODO 广播规则：抓一台 A4 的广播包，把厂商数据里的固定特征填进来
    defaultRule: NameContainsRule('A4'),
    smPrefix: '',
  ),
  SeriesProfile(
    id: 'T11',
    displayName: 'T11 系列',
    description: 'T11 · 蓝牙名 InnAIO-尾号 · 扫码输入 SM 码',
    icon: Icons.bluetooth_audio,
    accent: Color(0xFF00897B),
    codeMode: SeriesCodeMode.namePrefixWithTail,
    defaultRule: NamePrefixRule('InnAIO-'),
    smPrefix: 'C2010B',
    bleNamePrefix: 'InnAIO-',
  ),
  SeriesProfile(
    id: 'C3',
    displayName: 'C3 工牌系列',
    description: 'C3 工牌 · SM 码就是蓝牙名（如 ZEEKR2026…），原样连接',
    icon: Icons.badge_outlined,
    accent: Color(0xFF6A1B9A),
    codeMode: SeriesCodeMode.nameIsCode,
    defaultRule: NameContainsRule('ZEEKR'),
    bleNamePrefix: '',
  ),
  SeriesProfile(
    id: 'R4_5',
    displayName: 'R4-5 系列',
    description: 'R4-5 · 广播包过滤待适配（先按名称占位）',
    icon: Icons.memory,
    accent: Color(0xFFEF6C00),
    tag: '占坑',
    codeMode: SeriesCodeMode.codeInBroadcast,
    defaultRule: NameContainsRule('R45'),
  ),
  SeriesProfile(
    id: 'R4_7',
    displayName: 'R4-7 系列',
    description: 'R4-7 · 按蓝牙名称扫描（如 WeCom Note）',
    icon: Icons.electrical_services,
    accent: Color(0xFF455A64),
    tag: '占坑',
    codeMode: SeriesCodeMode.codeInBroadcast,
    defaultRule: NameContainsRule('WeCom'),
  ),
  SeriesProfile(
    id: 'T15',
    displayName: 'T15 系列',
    description: 'T15 · 广播包过滤待适配（先按名称占位）',
    icon: Icons.sensors,
    accent: Color(0xFF2E7D32),
    tag: '占坑',
    codeMode: SeriesCodeMode.namePrefixWithTail,
    defaultRule: NameContainsRule('T15'),
    bleNamePrefix: 'InnAIO-',
  ),
  SeriesProfile(
    id: 'GENERIC',
    displayName: '通用系列',
    description: '没有 SM 码：扫描附近设备，人工勾选后连接',
    icon: Icons.devices_other,
    accent: Color(0xFF546E7A),
    tag: '通用',
    codeMode: SeriesCodeMode.noCode,
    defaultRule: AnyDeviceRule(),
  ),
];
