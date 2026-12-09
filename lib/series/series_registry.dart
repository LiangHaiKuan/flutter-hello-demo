import 'package:flutter/material.dart';

import 'series_profile.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 系列注册表 —— **新增/调整系列只改这一个文件**。
///
/// 本分支（SN 烧录）只有两个系列真的能烧：
///   自营系列 / T11 系列 —— 点进去都是同一套「三种烧录入口」，
///   只是卡片名字和配色不同（现场按型号认，不用记同一个入口）。
///
/// 其余系列是**占坑**（[SeriesProfile.available] = false）：
/// 选择页上照样列出，点进去提示「待开发」，不进烧录流程。
/// 等真正要适配时，把规则填对、available 改 true 即可。
/// ═══════════════════════════════════════════════════════════════════
const List<SeriesProfile> kSeriesList = <SeriesProfile>[
  SeriesProfile(
    id: 'OWN',
    displayName: '自营系列',
    description: 'A4 / A4Pro / A4Plus / R4-6 / D1 · SN 烧录（T11 同款烧录流程）',
    icon: Icons.qr_code_2,
    accent: Color(0xFF1976D2),
    tag: '可用',
    codeMode: SeriesCodeMode.namePrefixWithTail,
    defaultRule: NamePrefixRule('InnAIO-'),
    bleNamePrefix: 'InnAIO-',
  ),
  SeriesProfile(
    id: 'T11',
    displayName: 'T11 系列',
    description: 'T11 · 蓝牙名 InnAIO-尾号 · SN 烧录（三种入口齐全）',
    icon: Icons.bluetooth_audio,
    accent: Color(0xFF00897B),
    tag: '可用',
    codeMode: SeriesCodeMode.namePrefixWithTail,
    defaultRule: NamePrefixRule('InnAIO-'),
    smPrefix: 'C2010B',
    bleNamePrefix: 'InnAIO-',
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
