import 'package:flutter/material.dart';

class RecordTable extends StatelessWidget {
  const RecordTable({
    super.key,
    required this.rows,
    this.maxHeight = 320,
  });

  final List<List<dynamic>> rows;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    if (rows.length <= 1) {
      return const SizedBox(
        height: 80,
        child: Center(child: Text('暂无记录', style: TextStyle(color: Colors.grey))),
      );
    }
    final columns = rows.first.length;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SingleChildScrollView(
          child: Table(
            defaultColumnWidth: const FixedColumnWidth(130),
            border: TableBorder.all(color: Colors.grey.shade300),
            children: [
              TableRow(
                decoration: BoxDecoration(color: Colors.blue.shade50),
                children: [
                  for (var i = 0; i < columns; i++)
                    Container(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        '${rows.first[i]}',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ),
                ],
              ),
              for (var r = 1; r < rows.length; r++)
                TableRow(
                  children: [
                    for (var c = 0; c < columns; c++)
                      Container(
                        padding: const EdgeInsets.all(8),
                        child: Text(
                          '${rows[r][c]}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
