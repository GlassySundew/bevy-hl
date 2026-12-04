@echo off
setlocal

set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
if /I "%~1"=="wasm" goto :build_wasm
set "BUILD_TYPE=Release"
if /I "%~1"=="debug" set "BUILD_TYPE=Debug"
if /I not "%~1"=="debug" if not "%~1"=="" if /I not "%~1"=="release" (
    echo Usage: build.bat [debug^|release^|wasm]
    exit /b 1
)
set "BUILD_DIR=%SCRIPT_DIR%\build-nmake"
if /I "%BUILD_TYPE%"=="Debug" set "BUILD_DIR=%SCRIPT_DIR%\build-nmake-debug"
set "HDLL=%BUILD_DIR%\bin\bevy.hdll"
set "PDB=%BUILD_DIR%\bin\bevy.pdb"
set "RUNTIME_DIR=%SCRIPT_DIR%\build-win\bin\%BUILD_TYPE%"
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"

if not exist "%VSWHERE%" (
    echo Visual Studio Installer's vswhere.exe was not found.
    exit /b 1
)
for /f "usebackq delims=" %%I in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VS_INSTALL=%%I"
if not defined VS_INSTALL (
    echo No Visual Studio C++ toolchain was found.
    exit /b 1
)
call "%VS_INSTALL%\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b %errorlevel%

cmake -S "%SCRIPT_DIR%" -B "%BUILD_DIR%" -G "NMake Makefiles" -DCMAKE_BUILD_TYPE=%BUILD_TYPE%
if errorlevel 1 exit /b %errorlevel%

cmake --build "%BUILD_DIR%" --config %BUILD_TYPE% --target bevy.hdll
if errorlevel 1 exit /b %errorlevel%

if not exist "%RUNTIME_DIR%" mkdir "%RUNTIME_DIR%"
if errorlevel 1 exit /b %errorlevel%
if /I "%BUILD_TYPE%"=="Debug" if not exist "%PDB%" (
    echo Missing debug symbols: %PDB%
    exit /b 1
)
copy /Y "%HDLL%" "%RUNTIME_DIR%\bevy.hdll" >nul
if errorlevel 1 exit /b %errorlevel%
if /I "%BUILD_TYPE%"=="Debug" (
    copy /Y "%PDB%" "%RUNTIME_DIR%\bevy.pdb" >nul
    if errorlevel 1 exit /b 1
)

echo.
echo Built bevy.hdll in:
echo   %RUNTIME_DIR%

exit /b 0

:build_wasm
rustup component add rust-src --toolchain nightly
if errorlevel 1 exit /b %errorlevel%
set "RUSTFLAGS=%RUSTFLAGS% -C target-feature=+atomics,+bulk-memory,+mutable-globals"
cargo +nightly -Z build-std=std,panic_abort build --manifest-path "%SCRIPT_DIR%\Cargo.toml" --target wasm32-unknown-emscripten --release
if errorlevel 1 exit /b %errorlevel%
echo Built WebAssembly archive in:
echo   %SCRIPT_DIR%\target\wasm32-unknown-emscripten\release\libbevy_hashlink_native.a

