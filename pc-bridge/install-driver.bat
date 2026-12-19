@echo off
chcp 65001 >nul
rem Использование: install-driver.bat "C:\путь\к\quest_bridge"
set "DRV=%~1"
if "%DRV%"=="" set "DRV=%~dp0quest_bridge"
set "REG=%ProgramFiles(x86)%\Steam\steamapps\common\SteamVR\bin\win64\vrpathreg.exe"
if not exist "%REG%" (
  echo Не найден vrpathreg.exe. Укажите путь к SteamVR вручную:
  echo   "...\SteamVR\bin\win64\vrpathreg.exe" adddriver "%DRV%"
  pause & exit /b 1
)
if not exist "%DRV%\driver.vrdrivermanifest" (
  echo В папке "%DRV%" нет driver.vrdrivermanifest. Скачайте драйвер из GitHub Actions (quest-bridge-driver^).
  pause & exit /b 1
)
"%REG%" adddriver "%DRV%"
"%REG%" show
echo.
echo Готово. Перезапустите SteamVR.
pause
