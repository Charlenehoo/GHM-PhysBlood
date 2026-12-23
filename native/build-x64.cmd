@echo off
setlocal
cd /d "%~dp0"
if /I not "%VSCMD_ARG_TGT_ARCH%"=="x64" exit /b 1
if not defined GMOD_MODULE_BASE set "GMOD_MODULE_BASE=%CD%\gmod-module-base"
if not exist "%GMOD_MODULE_BASE%\include\GarrysMod\Lua\Interface.h" exit /b 1
if not exist out mkdir out
cl /nologo /O2 /MT /EHsc /std:c++17 /DNDEBUG /DGMMODULE /I"%GMOD_MODULE_BASE%\include" /Foout\ /LD ghm_physblood.cpp /Fe:out\gmcl_ghmpb_native_v6_win64.dll /link /OPT:REF /OPT:ICF || exit /b 1
call remix\build.cmd || exit /b 1
