@echo off
setlocal
pushd "%~dp0" || exit /b 1
rem Flutter looks for vswhere under ProgramFiles(x86), which may be redirected.
if not exist "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" if exist "%SystemDrive%\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe" set "ProgramFiles(x86)=%SystemDrive%\Program Files (x86)"
call flutter precache --windows || goto failed
call flutter pub get || goto failed
call flutter build windows --release --no-pub || goto failed
echo Built codex_remote_client.exe. Keep the EXE, DLLs and data folder together.
if /i "%~1"=="zip" (
    python windows\package_portable.py || goto failed
)
if /i "%~1"=="msi" (
    python windows\package_msi.py || goto failed
)
popd
exit /b 0

:failed
echo Windows build failed. See the output above.
popd
exit /b 1
