import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// ═══════════════════════════════════════════════════════════════════
/// 固件选择（所有系列共用）：选 .bin → 回到 App 后弹「二次确认」。
///
/// 为什么必须二次确认：产线上选错固件 = 设备刷成别的型号，可能直接变砖。
/// 所以文件名、大小、路径都摆出来让人再看一眼。
///
/// 各系列首页都调 [pickFirmwareWithConfirm]，不要各自实现，避免行为不一致。
/// ═══════════════════════════════════════════════════════════════════

/// 已选固件（已做连续内存拷贝，协议层可直接取 buffer）。
class PickedFirmware {
  const PickedFirmware({
    required this.data,
    required this.name,
    required this.size,
  });

  final ByteData data;

  /// 固件文件名（写入数据记录 CSV 第 1 行第 3 列）。
  /// 注意：它只是**文件名**，与设备回包里的固件版本号是两回事，别混。
  final String name;
  final int size;
}

/// 文件大小的可读文本（B / KB / MB）。
String formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB';
}

/// 选固件 + 二次确认。
/// 返回 null 表示用户放弃（取消选择 / 在确认框点取消）。
Future<PickedFirmware?> pickFirmwareWithConfirm(BuildContext context) async {
  while (true) {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['bin'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;
    final file = result.files.single;
    final rawBytes = file.bytes;
    if (rawBytes == null) return null;

    // file_picker 返回的 bytes 可能是带 offset 的 view（指向更大的内部 buffer）。
    // 直接 sublistView 会让协议层 buffer.asUint8List(0) 取到错误起点，
    // 这里做一份连续拷贝，确保 offsetInBytes = 0。
    final bytes = Uint8List.fromList(rawBytes);
    final picked = PickedFirmware(
      data: ByteData.sublistView(bytes),
      name: file.name,
      size: bytes.length,
    );

    if (!context.mounted) return null;
    final action = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ConfirmFirmwareDialog(picked: picked),
    );

    if (action == 'ok') return picked;
    if (action != 'again') return null;
    // 'again' → 回到循环重新选
  }
}

class _ConfirmFirmwareDialog extends StatelessWidget {
  const _ConfirmFirmwareDialog({required this.picked});

  final PickedFirmware picked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return AlertDialog(
      title: const Row(children: [
        Icon(Icons.fact_check_outlined, size: 22),
        SizedBox(width: 8),
        Text('确认固件'),
      ]),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    picked.name,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text('大小：${formatFileSize(picked.size)}',
                      style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.errorContainer.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: cs.error.withValues(alpha: 0.3)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 18, color: cs.error),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '固件必须与本次要升级的产品系列/型号一致。'
                      '选错固件会把设备刷成别的型号，可能导致无法开机。',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: cs.onErrorContainer, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop('again'),
          child: const Text('重新选择'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop('cancel'),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop('ok'),
          child: const Text('确认使用'),
        ),
      ],
    );
  }
}
