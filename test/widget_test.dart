// 这是基础的 Flutter widget 冒烟测试 + 核心模型单测。
//
// 本项目主要功能是设备 BLE OTA（依赖真机与蓝牙环境），不适合纯 widget 逻辑测试，
// 因此这里只覆盖：
//   1. App 能正常启动并渲染首页（冒烟测试）；
//   2. 队列任务模型 [QueueTask] 的状态流转（纯逻辑，无外部依赖）。

import 'package:a4_ota_demo/main.dart';
import 'package:a4_ota_demo/queue/queue_task.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('QueueTask', () {
    test('初始状态为 pending，且非终结/非运行中', () {
      final task = QueueTask('123456');
      expect(task.sn, '123456');
      expect(task.status, TaskStatus.pending);
      expect(task.isRunning, isFalse);
      expect(task.isFinished, isFalse);
      expect(task.progress, 0);
    });

    test('update 能流转状态并通知监听者', () {
      final task = QueueTask('SN001');
      var notifyCount = 0;
      task.addListener(() => notifyCount++);

      task.update(status: TaskStatus.upgrading, progress: 0.5);
      expect(task.status, TaskStatus.upgrading);
      expect(task.progress, 0.5);
      expect(task.isRunning, isTrue);
      expect(notifyCount, greaterThan(0));
    });

    test('isFinished 在 success/failed/skipped 时为 true', () {
      final task = QueueTask('SN002');

      task.update(status: TaskStatus.success, durationMs: 1000);
      expect(task.isFinished, isTrue);

      task.update(status: TaskStatus.failed, errorMessage: '超时');
      expect(task.isFinished, isTrue);
      expect(task.errorMessage, '超时');

      task.update(status: TaskStatus.skipped);
      expect(task.isFinished, isTrue);
    });

    test('markSkipped 在 pending 时生效', () {
      final task = QueueTask('SN003');
      task.markSkipped();
      expect(task.status, TaskStatus.skipped);
      expect(task.isFinished, isTrue);
    });
  });

  group('App 冒烟测试', () {
    testWidgets('启动后应渲染首页标题与输入区', (WidgetTester tester) async {
      await tester.pumpWidget(const A4OtaApp());
      await tester.pumpAndSettle();

      // 标题
      expect(find.text('A4系列批量OTA升级工具'), findsOneWidget);
      // 两个步骤卡片标题
      expect(find.text('① 选择固件'), findsOneWidget);
      expect(find.text('② 输入设备 SN'), findsOneWidget);
      // 启动按钮文字（未选固件时为禁用态，但文字存在）
      expect(find.text('开始批量升级'), findsOneWidget);
    });
  });
}
