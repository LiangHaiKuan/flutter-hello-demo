import 'package:flutter/material.dart';

/// 固件选择卡片（各系列首页共用）。
class FirmwareCard extends StatelessWidget {
  const FirmwareCard({
    super.key,
    required this.firmwareName,
    required this.firmwareSize,
    required this.onPick,
  });

  final String? firmwareName;
  final int? firmwareSize;
  final VoidCallback onPick;

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final selected = firmwareName != null;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected
              ? cs.primary.withValues(alpha: 0.5)
              : cs.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.memory, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Text('① 选择固件',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(selected ? Icons.check_circle : Icons.file_present,
                      size: 20,
                      color: selected ? cs.primary : cs.outline),
                  const SizedBox(width: 10),
                  Expanded(
                    child: selected
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(firmwareName!,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w500),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              if (firmwareSize != null)
                                Text(formatBytes(firmwareSize!),
                                    style: theme.textTheme.bodySmall),
                            ],
                          )
                        : Text('未选择固件文件',
                            style: TextStyle(color: cs.outline)),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.folder_open, size: 18),
                    label: const Text('选择'),
                    onPressed: onPick,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
