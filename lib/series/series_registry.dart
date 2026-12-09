import 'package:flutter/material.dart';

import 'series_profile.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 系列注册表 —— **新增/调整系列只改这一个文件**。
///
/// 本分支（SN 烧录）有两个**完全独立**的系列：
///
///   自营系列 —— 三个入口（单个号码 / 表格 SN / 表格 HEX），
///              SN 自己拼 `FF55AA10F4` 头，回包按 `FF55AA01F4 01/00` 判，
///              搜索**默认不过滤名字**（附近设备全列出来）。
///
///   T11 系列 —— 照旧 uni app **1:1 复刻**（协议一致，UI 不照搬）：
///              两个入口（表格烧录 / 扫码输入），payload 直接取表格现成的列，
///              回包按 `111111 / 000000` 判，搜索默认名称包含 InnAIO。
///
/// 两者共用同一个 App 壳，但配置、表格、记录、协议各存各的，互不影响。
///
/// 其余系列是**占坑**（[SeriesProfile.available] = false）：
/// 选择页上照样列出，点进去提示「待开发」，不进烧录流程。
/// ═══════════════════════════════════════════════════════════════════
const List<SeriesProfile> kSeriesList = <SeriesProfile>[
  SeriesProfile(
    id: 'OWN',
    displayName: '自营系列',
    description: 'A4 / A4Pro / A4Plus / R4-6 / D1 · 独立 SN 烧录协议',
    icon: Icons.qr_code_2,
    accent: Color(0xFF1976D2),
    tag: '可用',
    codeMode: SeriesCodeMode.noCode,
    // 自营系列认设备不靠名字：附近所有设备都列出来，人工挑
    defaultRule: AnyDeviceRule(),
    bleNamePrefix: '',
    spec: SeriesSpec.own,
  ),
  SeriesProfile(
    id: 'T11',
    displayName: 'T11 系列',
    description: 'T11 · 照旧版 App 1:1 复刻（表格烧录 / 扫码输入）',
    icon: Icons.bluetooth_audio,
    accent: Color(0xFF00897B),
    tag: '可用',
    codeMode: SeriesCodeMode.namePrefixWithTail,
    defaultRule: NameContainsRule('InnAIO'),
    bleNamePrefix: 'InnAIO-',
    spec: SeriesSpec.t11,
  ),
  SeriesProfile(
    id: 'C3',
    displayName: 'C3 工牌系列',
    description: 'C3 工牌 · 烧录流程待开发',
    icon: Icons.badge_outlined,
    accent: Color(0xFF6A1B9A),
    tag: '占坑待开发',
    codeMode: SeriesCodeMode.nameIsCode,
    defaultRule: NameContainsRule('ZEEKR'),
    available: false,
  ),
  SeriesProfile(
    id: 'R4_5',
    displayName: 'R4-5 系列',
    description: 'R4-5 · 烧录流程待开发',
    icon: Icons.memory,
    accent: Color(0xFFEF6C00),
    tag: '占坑待开发',
    codeMode: SeriesCodeMode.codeInBroadcast,
    defaultRule: NameContainsRule('R45'),
    available: false,
  ),
  SeriesProfile(
    id: 'R4_7',
    displayName: 'R4-7 系列',
    description: 'R4-7 · 烧录流程待开发',
    icon: Icons.electrical_services,
    accent: Color(0xFF455A64),
    tag: '占坑待开发',
    codeMode: SeriesCodeMode.codeInBroadcast,
    defaultRule: NameContainsRule('WeCom'),
    available: false,
  ),
  SeriesProfile(
    id: 'T15',
    displayName: 'T15 系列',
    description: 'T15 · 烧录流程待开发',
    icon: Icons.sensors,
    accent: Color(0xFF2E7D32),
    tag: '占坑待开发',
    codeMode: SeriesCodeMode.namePrefixWithTail,
    defaultRule: NameContainsRule('T15'),
    bleNamePrefix: 'InnAIO-',
    available: false,
  ),
];
