@echo off
chcp 65001 >nul
title Day Aeri iOS len GitHub (LongTran5/aeri-ios)
cd /d "%~dp0.."

echo Dang day ma nguon len https://github.com/LongTran5/aeri-ios.git ...
echo (Neu hien bang dang nhap GitHub, hay chon "Sign in with your browser")
echo.

git push -u origin main
if errorlevel 1 (
  echo.
  echo [!] Day code that bai. Kiem tra lai dang nhap GitHub phia tren.
  pause
  exit /b 1
)

git push -f origin v1.0.0
echo.
echo ==============================================================
echo  THANH CONG! GitHub Actions dang tu dong build Aeri-iOS.ipa
echo  Hay F5 lai trang GitHub -> bam tab "Actions" (doi ~2-3 phut)
echo ==============================================================
pause
