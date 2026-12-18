@echo off
chcp 65001 >nul
REM PharmaSys - Windows Release build. Double-click this file.
REM Output: Desktop\PharmaSys (copy this whole folder to each device)
cd /d "%~dp0admin_flutter"
echo [1/4] flutter clean ...
call flutter clean
echo [2/4] flutter pub get ...
call flutter pub get || goto :fail
echo [3/4] flutter build windows --release ...
if exist "%~dp0.env" (
  call flutter build windows --release --dart-define-from-file="%~dp0.env" || goto :fail
) else (
  call flutter build windows --release || goto :fail
)
echo [4/4] copy to Desktop\PharmaSys ...
if exist "%USERPROFILE%\Desktop\PharmaSys" rmdir /s /q "%USERPROFILE%\Desktop\PharmaSys"
xcopy /e /i /y "build\windows\x64\runner\Release" "%USERPROFILE%\Desktop\PharmaSys" >nul || goto :fail
echo.
echo DONE: %USERPROFILE%\Desktop\PharmaSys\PharmaSys.exe
pause
exit /b 0
:fail
echo.
echo BUILD FAILED - send a screenshot of this window.
pause
exit /b 1
