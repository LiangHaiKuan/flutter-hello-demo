@echo off
chcp 65001 >nul
title A4 OTA stage log（阶段日志）
echo ============================================================
echo  阶段日志（中文里程碑，一行一步）
echo  Ctrl+S = 暂停滚动   Ctrl+Q = 继续
echo  Ctrl+C = 退出本窗口
echo ============================================================
echo.
echo checking device...
"E:\tools\platform-tools\adb.exe" devices
echo.
echo 正在清空旧日志并开始抓取...
echo 提示：如果窗口里迟迟没有输出，是正常的——只有 App 有动作时才会打日志。
echo       请打开手机上的 App，选固件 / 扫码 / 点开始升级，日志就会滚出来。
echo.
"E:\tools\platform-tools\adb.exe" logcat -c
"E:\tools\platform-tools\adb.exe" logcat -v time flutter:V *:S | findstr /C:"[A4STAGE]"
echo.
echo 日志已结束（adb 已退出）。
pause
