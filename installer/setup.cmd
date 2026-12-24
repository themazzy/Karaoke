@echo off
rem Run by the installer: downloads Python and the song importer's packages
rem (low-spec set, no PyTorch) into this folder.
setlocal
cd /d "%~dp0"
set "UV_PYTHON_INSTALL_DIR=%~dp0python"
set "UV_CACHE_DIR=%~dp0uv-cache"
set "UV_PYTHON_PREFERENCE=only-managed"
"%~dp0tools\uv.exe" sync --project "%~dp0generator" --extra youtube --no-dev --frozen --python 3.11
if errorlevel 1 exit /b 1
rem The packages are copied into generator\.venv; the download cache is not needed.
"%~dp0tools\uv.exe" cache clean >nul 2>&1
"%~dp0tools\uv.exe" run --project "%~dp0generator" --no-sync karaoke-gen --help >nul
if errorlevel 1 exit /b 1
exit /b 0
