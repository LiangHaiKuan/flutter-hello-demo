@echo off
chcp 65001 >nul
title 查看手机全部日志（排查蓝牙问题用）
set ADB=E://tools//platform-tools//adb.exe

echo ============================================
echo   全部日志会刷得很快，建议先复现问题再回看
echo   找关键字：A4STAGE（App 的中文阶段日志）
echo ============================================
echo.
"%ADB%" devices
echo.
pause

"%ADB%" logcat -v time
pause
