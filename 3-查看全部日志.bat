@echo off
chcp 65001 >nul
title A4 OTA full log（全部日志）
echo ============================================================
echo  全部日志（含 Flutter 框架输出、异常堆栈）
echo  Ctrl+S = 暂停滚动   Ctrl+Q = 继续
echo  Ctrl+C = 退出本窗口
echo ============================================================
echo.
"E:\tools\platform-tools\adb.exe" devices
echo.
echo 正在清空旧日志并开始抓取...
echo 提示：窗口一开始是空的属于正常现象，App 有输出才会滚动。
echo.
"E:\tools\platform-tools\adb.exe" logcat -c
"E:\tools\platform-tools\adb.exe" logcat -v time flutter:V *:S
echo.
echo 日志已结束（adb 已退出）。
pause
