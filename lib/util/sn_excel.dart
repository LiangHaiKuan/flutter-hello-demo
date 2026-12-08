import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// SN 标准长度（与首页保持一致）。
const int _kSnLength = 16;

/// Excel 导入/导出工具。
///
/// 注意：`excel` 库（4.0.6）有已知 bug——遇到 numFmtId < 164 的自定义数字格式会抛
/// `custom numFmtId starts at 164 but found a value of XX`（见
/// https://github.com/justkawal/excel/issues/296）。
/// 本工具在解析前先对 .xlsx 做预处理：删除 styles.xml 中 numFmtId < 164 的条目，
/// 规避该 bug（SN 为文本，不依赖数字格式）。
class SnExcel {
  SnExcel._();

  /// 从 .xlsx 文件字节解析 SN 列表。
  ///
  /// [bytes] 完整的 .xlsx 文件内容。
  /// 返回（合法SN列表, 被跳过的非空单元格数）。
  static (List<String> sns, int skipped) parse(Uint8List bytes) {
    final sanitized = _sanitizeXlsx(bytes);
    final excel = Excel.decodeBytes(sanitized);
    if (excel.tables.isEmpty) return (<String>[], 0);
    final sheet = excel.tables.values.first;

    final sns = <String>[];
    final seen = <String>{};
    var skipped = 0;

    for (var row = 0; row < sheet.maxRows; row++) {
      final rowCells = sheet.row(row);
      if (rowCells.isEmpty) continue;
      final cell = rowCells.first;
      final text = _cellToString(cell?.value);
      if (text.trim().isEmpty) continue;

      final cleaned = text.trim();
      if (_isSn(cleaned) && seen.add(cleaned)) {
        sns.add(cleaned);
      } else {
        skipped++;
      }
    }
    return (sns, skipped);
  }

  /// 预处理 .xlsx 字节，规避 excel 库 numFmtId < 164 的 bug。
  ///
  /// .xlsx 是 ZIP 包，styles.xml 在 `xl/styles.xml`。
  /// 删除 `<numFmts>` 里 numFmtId < 164 的 `<numFmt>` 条目，
  /// 并把这些 id 从 `<cellXfs>` 的 numFmtId 属性改成 0（通用格式）。
  static Uint8List _sanitizeXlsx(Uint8List bytes) {
    try {
      final archive = ZipDecoder().decodeBytes(bytes);
      final stylesFile = archive.findFile('xl/styles.xml');
      if (stylesFile == null) return bytes;

      final raw = stylesFile.content as List<int>;
      var xml = utf8.decode(raw, allowMalformed: true);

      // 收集所有 <numFmt numFmtId="XX" .../>，标记 < 164 的 id
      final badIds = <String>{};
      final numFmtRe = RegExp(r'<numFmt\b[^>]*numFmtId="(\d+)"[^>]*/>');
      for (final m in numFmtRe.allMatches(xml)) {
        final id = m.group(1)!;
        final idVal = int.tryParse(id) ?? 0;
        if (idVal < 164) badIds.add(id);
      }
      if (badIds.isEmpty) return bytes; // 无需处理

      // 1) 删除这些 numFmt 条目
      xml = xml.replaceAllMapped(numFmtRe, (m) {
        final id = m.group(1)!;
        return badIds.contains(id) ? '' : m.group(0)!;
      });
      // 清理空的 <numFmts></numFmts> 或 <numFmts/>
      xml = xml.replaceAll(RegExp(r'<numFmts\s*>?\s*</numFmts>'), '');
      xml = xml.replaceAll(RegExp(r'<numFmts\s*/>'), '');

      // 2) 把 cellXfs 里引用这些 id 的 numFmtId 改成 0
      for (final id in badIds) {
        xml = xml.replaceAll('numFmtId="$id"', 'numFmtId="0"');
      }

      // 写回 archive 并重新打包：移除原 styles.xml，添加修改后的
      archive.removeFile(stylesFile);
      final newContent = Uint8List.fromList(utf8.encode(xml));
      archive.addFile(
        ArchiveFile('xl/styles.xml', newContent.length, newContent),
      );
      final encoded = ZipEncoder().encode(archive);
      if (encoded == null) return bytes;
      return Uint8List.fromList(encoded);
    } catch (e) {
      debugPrint('[A4OTA] xlsx 预处理失败（按原文件继续）: $e');
      return bytes;
    }
  }

  /// 把 [CellValue] 转成字符串，兼容各子类型。
  static String _cellToString(CellValue? v) {
    if (v == null) return '';
    if (v is TextCellValue) {
      return v.value.text ?? v.value.toString();
    }
    if (v is IntCellValue) return v.value.toString();
    if (v is DoubleCellValue) {
      final d = v.value;
      if (d == d.roundToDouble()) return d.round().toString();
      return d.toString();
    }
    return v.toString();
  }

  static bool _isSn(String s) =>
      s.length == _kSnLength && int.tryParse(s) != null;

  /// 【白名单导入用】从 .xlsx 的指定列（0 起）提取全部非空单元格文本。
  ///
  /// 与 [parse] 的区别：
  /// - 不做 16 位纯数字校验（SM 码可能是任意格式）；
  /// - 列可选（用户在下拉框里指定 SM 码在第几列）。
  /// 返回去重、去空白后的列表，保持行序。
  ///
  /// 静态方法、不碰平台通道，可在 isolate 中经 [compute] 调用
  /// （10 万行解析可能要几秒，不能卡 UI 线程）。
  static List<String> parseColumn(Uint8List bytes, int columnIndex) {
    final sanitized = _sanitizeXlsx(bytes);
    final excel = Excel.decodeBytes(sanitized);
    if (excel.tables.isEmpty) return const <String>[];
    final sheet = excel.tables.values.first;

    final out = <String>[];
    final seen = <String>{};
    for (var row = 0; row < sheet.maxRows; row++) {
      final cells = sheet.row(row);
      if (columnIndex >= cells.length) continue;
      final text = _cellToString(cells[columnIndex]?.value).trim();
      if (text.isEmpty) continue;
      if (seen.add(text)) out.add(text);
    }
    return out;
  }

  /// 生成并保存 SN 导入模板到本地文件，返回文件路径。
  static Future<String> exportTemplate() async {
    final excel = Excel.createExcel();
    const sheetName = 'SN导入';
    final sheet = excel[sheetName];

    final titleStyle = CellStyle(
      bold: true,
      fontSize: 16,
      fontColorHex: ExcelColor.fromHexString('FF1976D2'),
    );
    final descStyle = CellStyle(
      italic: true,
      fontSize: 11,
      fontColorHex: ExcelColor.fromHexString('FF888888'),
    );
    final headerStyle = CellStyle(
      bold: true,
      fontSize: 12,
      fontColorHex: ExcelColor.fromHexString('FFFFFFFF'),
      backgroundColorHex: ExcelColor.fromHexString('FF1976D2'),
      horizontalAlign: HorizontalAlign.Center,
    );
    final exampleStyle = CellStyle(
      italic: true,
      fontSize: 11,
      fontColorHex: ExcelColor.fromHexString('FFBBBBBB'),
    );

    sheet.cell(CellIndex.indexByString('A1')).value = TextCellValue('A4 设备 SN 批量导入表');
    sheet.cell(CellIndex.indexByString('A1')).cellStyle = titleStyle;

    sheet.cell(CellIndex.indexByString('A2')).value = TextCellValue(
        '请在下方 A 列依次填入设备 SN（16 位纯数字），每行一个，无需表头以外的其它列。');
    sheet.cell(CellIndex.indexByString('A2')).cellStyle = descStyle;

    sheet.cell(CellIndex.indexByString('A3')).value = TextCellValue('SN');
    sheet.cell(CellIndex.indexByString('A3')).cellStyle = headerStyle;

    const examples = ['2603190202400210', '2607060101300007', '2606260101400028'];
    for (var i = 0; i < examples.length; i++) {
      final ref = 'A${4 + i}';
      sheet.cell(CellIndex.indexByString(ref)).value = TextCellValue(examples[i]);
      sheet.cell(CellIndex.indexByString(ref)).cellStyle = exampleStyle;
    }

    sheet.setColumnWidth(0, 28);

    for (final name in excel.sheets.keys.toList()) {
      if (name != sheetName) excel.delete(name);
    }

    final bytes = excel.save();
    if (bytes == null) throw Exception('生成模板失败');

    final dir = await getApplicationDocumentsDirectory();
    final path = '${dir.path}/A4_SN_导入模板.xlsx';
    final file = File(path);
    await file.writeAsBytes(bytes);
    return path;
  }
}
