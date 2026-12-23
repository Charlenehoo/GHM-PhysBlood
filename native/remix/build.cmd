@echo off
setlocal
cd /d "%~dp0"
if not defined GMOD_MODULE_BASE set "GMOD_MODULE_BASE=..\gmod-module-base"
if not exist "%GMOD_MODULE_BASE%\include\GarrysMod\Lua\Interface.h" exit /b 1
if /I not "%VSCMD_ARG_TGT_ARCH%"=="x64" exit /b 1
 python -B compile.py || exit /b 1
 cl /nologo /std:c++17 /EHsc /O2 /MT /D_CRT_SECURE_NO_WARNINGS bake.cpp d3dcompiler.lib || exit /b 1
 bake.exe || exit /b 1
cl /nologo /std:c++17 /O2 /EHsc /MT /DNDEBUG /DGMMODULE /I"%GMOD_MODULE_BASE%\include" /LD module.cpp d3d11.lib dxgi.lib /Fe:gmcl_ghmpb_remix_win64.dll /link /OPT:REF /OPT:ICF
exit /b %errorlevel%
