import 'package:flutter/material.dart';

import '../config/ota_config.dart';
import '../data/code_list_store.dart';
import '../series/product_series.dart';
import 'blacklist_dialog.dart';
import 'whitelist_page.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 「升级配置」容器（首页「注意事项」上方）
///
/// 【后续新增配置项】只需在下面 `children` 的配置项区里加一行控件，
/// 容器会**自动撑高**（内部是普通 Column，没有固定高度）。
///
/// 可复用的行控件：
/// - [_ConfigCheck]    复选框行（带说明文字）
/// - [_ListRow]        黑/白名单行（复选框 + 标签 + 「查看」按钮）
/// 如需滑块/输入框类配置，照着 [_ConfigCheck] 再写一个同类小控件即可。
/// ═══════════════════════════════════════════════════════════════════
class ConfigCard extends StatelessWidget {
  const ConfigCard({
    super.key,
    required this.config,
    required this.codeLists,
    this.indexLabel = '④',
    this.series,
  });

  final OtaConfig config;

  /// 黑白名单仓库（按系列隔离持久化，见 [CodeListStore]）。
  final CodeListStore codeLists;

  /// 容器序号标签（各系列容器顺序一致，默认「④」）。
  final String indexLabel;

  /// 当前系列（决定是否显示「SM码前缀」等系列专属配置项）。
  final ProductSeries? series;

  /// 纯测试模式的二次确认。
  ///
  /// 这是个「危险开关」：打开后不再验证设备是否真的升级成功，
  /// 只确认 bin 完整下发。所以必须弹框让人再看一遍。
  Future<void> _toggleTestMode(BuildContext context, bool value) async {
    if (!value) {
      config.testMode = false;
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final cs = theme.colorScheme;
        return AlertDialog(
          title: Row(children: [
            Icon(Icons.science_outlined, size: 22, color: cs.error),
            const SizedBox(width: 8),
            const Text('开启纯测试模式？'),
          ]),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: cs.error.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.warning_amber_rounded,
                          size: 18, color: cs.error),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '这只是测试使用，不用于正式生产。',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: cs.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '开启后每台的判定标准变成：\n'
                  '只要 bin 完整下发到设备就算成功。\n\n'
                  '• 不等设备重启\n'
                  '• 不回连设备\n'
                  '• 不比对前后版本号\n'
                  '• 不下载「震动」成功指令\n\n'
                  '设备到底有没有刷进去、能不能正常开机，本模式不负责确认。',
                  style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('我了解，开启测试'),
            ),
          ],
        );
      },
    );
    if (ok == true) config.testMode = true;
  }

  /// 勾选白名单 → 自动打开配置页：
  /// - 页面「确定」→ 保持勾选（名单已在页内写入仓库）；
  /// - 页面「取消」/系统返回 → 回退为不勾选（用户没完成配置）。
  /// 取消勾选 → 直接关闭（名单保留在仓库里，下次勾选还能用）。
  Future<void> _toggleWhitelist(BuildContext context, bool value) async {
    if (!value) {
      codeLists.setWhitelistEnabled(false);
      return;
    }
    codeLists.setWhitelistEnabled(true); // 先勾上，配置失败再回退
    await _openWhitelistPage(context, rememberToggle: true);
  }

  /// 打开白名单配置页。[rememberToggle] 为 true 时，用户取消则回退勾选。
  Future<void> _openWhitelistPage(
    BuildContext context, {
    required bool rememberToggle,
  }) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => WhitelistPage(store: codeLists)),
    );
    if (ok == false && rememberToggle) {
      codeLists.setWhitelistEnabled(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ---- 标题 ----
            Row(
              children: [
                Icon(Icons.tune, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Text('$indexLabel 升级配置',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 10),

            // ==================== 配置项（新增项加在这里）====================
            _ConfigCheck(
              icon: Icons.compare_arrows,
              value: config.compareVersion,
              onChanged: (v) => config.compareVersion = v,
              title: '前后版本对比',
              subtitle: config.compareVersion
                  ? '升级前后版本号必须不同才算成功；相同 → 判为失败（不震动）'
                  : '不比对版本，回连成功后直接下发震动指令；前后版本号仍写入记录表',
            ),
            // ---- 版本查询指令（仅自营SN码系列 / C3工牌显示）----
            // 自营默认勾选（0x93 内容多），C3 默认不勾（用 0x17 正确指令）。
            if (series?.supportsInfo93Switch ?? false) ...[
              const _ConfigGap(),
              _ConfigCheck(
                icon: Icons.autorenew,
                value: config.useInfo93,
                onChanged: (v) => config.useInfo93 = v,
                title: '使用错位 0x93 指令获取版本号和其他内容',
                subtitle: config.useInfo93
                    ? '当前用 0x93 错位指令：能拿到 MAC / SN / 电量 / TF / 版本号等更多内容'
                    : '当前用 FF 55 AA 00 17 正确指令：只能拿到版本号（vX.Y.Z），'
                        '记录表中其它设备信息列留空',
              ),
            ],
            const _ConfigGap(),
            _ConfigCheck(
              icon: Icons.volume_up_outlined,
              value: config.voiceEnabled,
              onChanged: (v) => config.voiceEnabled = v,
              title: '结果语音播报',
              subtitle: config.voiceEnabled
                  ? '每台结束播报「成功/失败」，全部结束播报「全部OTA结束」'
                  : '关闭语音提示（产线安静环境下使用）',
            ),
            const _ConfigGap(),
            _ConfigCheck(
              icon: Icons.science_outlined,
              value: config.testMode,
              danger: true,
              onChanged: (v) => _toggleTestMode(context, v),
              title: '纯测试模式（仅测试使用）',
              subtitle: config.testMode
                  ? '⚠️ 只确认 bin 完整下发即算完成：不等重启、不回连、不比对版本、不下载震动指令'
                  : '默认关闭。仅用于验证固件包能否被设备完整接收，正式生产请勿勾选',
            ),
            const _ConfigGap(),

            // ---- 黑名单（默认不启用；按系列隔离记忆）----
            AnimatedBuilder(
              animation: codeLists,
              builder: (context, _) => _ListRow(
                checkboxValue: codeLists.blacklistEnabled,
                title: '黑名单',
                icon: Icons.block,
                buttonLabel: '查看',
                subtitle: codeLists.blacklistEnabled
                    ? '已启用：扫码输入里出现名单内的 SM 码将被拦截（当前 ${codeLists.blacklistCount} 条）'
                    : '未启用（默认）。启用后名单内的 SM 码会被拦截、不升级；当前已存 ${codeLists.blacklistCount} 条',
                onChanged: (v) => codeLists.setBlacklistEnabled(v),
                onView: () => showBlacklistEditor(context, codeLists),
              ),
            ),
            const _ConfigGap(),

            // ---- 白名单（默认不启用；勾选自动打开配置页）----
            AnimatedBuilder(
              animation: codeLists,
              builder: (context, _) => _ListRow(
                checkboxValue: codeLists.whitelistEnabled,
                title: '白名单',
                icon: Icons.verified_user_outlined,
                buttonLabel: '查看/配置',
                subtitle: codeLists.whitelistEnabled
                    ? '已启用：只有名单内的 SM 码能升级（当前 ${codeLists.whitelistCount} 条）'
                    : '未启用（默认）。启用后只有名单内的 SM 码能升级；当前已存 ${codeLists.whitelistCount} 条',
                onChanged: (v) => _toggleWhitelist(context, v),
                onView: () => _openWhitelistPage(context, rememberToggle: false),
              ),
            ),

            // ---- SM码前缀（仅名称前缀匹配系列显示，如 T11）----
            if (series?.connectMode == SeriesConnectMode.bleNamePrefix) ...[
              const _ConfigGap(),
              _SmPrefixRow(config: config),
            ],
            // ==================== 配置项结束 ====================
          ],
        ),
      ),
    );
  }
}

/// 配置项之间的间隔（新增项时自动带上间距）。
class _ConfigGap extends StatelessWidget {
  const _ConfigGap();

  @override
  Widget build(BuildContext context) => const SizedBox(height: 8);
}

/// SM码前缀输入行（T11 等名称前缀匹配系列专属）。
///
/// 输入框打开页面时读一次值，改动即时写回存储（单向，绝不回读重建），
/// 规避 ChangeNotifier + 表单双向绑定成环的老坑。
class _SmPrefixRow extends StatefulWidget {
  const _SmPrefixRow({required this.config});

  final OtaConfig config;

  @override
  State<_SmPrefixRow> createState() => _SmPrefixRowState();
}

class _SmPrefixRowState extends State<_SmPrefixRow> {
  late final TextEditingController _ctl =
      TextEditingController(text: widget.config.smPrefix);

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final prefix = widget.config.smPrefix;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.qr_code_2, size: 16,
            color: prefix.isNotEmpty ? cs.primary : cs.outline),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('SM码前缀',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(
                '完整 SM 码 = 前缀 + 尾号，用于数据记录与黑白名单；'
                '蓝牙连接固定用 InnAIO-尾号。留空 = 记录纯尾号。当前：'
                '${prefix.isEmpty ? '（空）' : '$prefix + 尾号'}',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: cs.onSurfaceVariant, height: 1.35),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: 180,
                child: TextField(
                  controller: _ctl,
                  onChanged: (v) => widget.config.smPrefix = v,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    hintText: 'C2010B',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 黑/白名单行：复选框 + 标签 + 「查看」按钮。
/// 布局：`[☑] [标签/说明…] [查看]`——按钮固定右侧，说明文字自动换行。
class _ListRow extends StatelessWidget {
  const _ListRow({
    required this.checkboxValue,
    required this.title,
    required this.icon,
    required this.buttonLabel,
    required this.subtitle,
    required this.onChanged,
    required this.onView,
  });

  final bool checkboxValue;
  final String title;
  final IconData icon;
  final String buttonLabel;
  final String subtitle;
  final ValueChanged<bool> onChanged;
  final VoidCallback onView;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final active = checkboxValue;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => onChanged(!checkboxValue),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 34,
            height: 34,
            child: Checkbox(
              value: checkboxValue,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (v) => onChanged(v ?? false),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon,
                        size: 16, color: active ? cs.primary : cs.outline),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        title,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: active ? cs.onSurface : cs.outline,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: active ? cs.onSurfaceVariant : cs.outline,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            // 事件不冒泡：点按钮只打开编辑，不切换勾选
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            ),
            onPressed: onView,
            child: Text(buttonLabel),
          ),
        ],
      ),
    );
  }
}

/// 复选框配置行：左侧勾选框（或图标），右侧标题 + 说明；
/// 点标题区域也能切换，触摸目标更大，戴手套也好点。
class _ConfigCheck extends StatelessWidget {
  const _ConfigCheck({
    required this.value,
    required this.onChanged,
    required this.title,
    required this.subtitle,
    this.icon,
    this.danger = false,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String title;
  final String subtitle;
  final IconData? icon;

  /// 危险开关（如纯测试模式）：打开时整行用警示色，避免忘了关。
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final alert = danger && value;
    final active = value;
    final activeColor = alert ? Colors.red.shade700 : cs.primary;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => onChanged(!value),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 34,
            height: 34,
            child: Checkbox(
              value: value,
              activeColor: alert ? Colors.red.shade700 : null,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (v) => onChanged(v ?? false),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (icon != null) ...[
                      Icon(icon!, size: 16, color: active ? activeColor : cs.outline),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: Text(
                        title,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: alert
                              ? Colors.red.shade700
                              : (active ? cs.onSurface : cs.outline),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: alert ? Colors.red.shade700 : cs.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
