; Karaoke low-spec installer for Windows. Built by installer/build.sh, which
; stages everything in installer/build/stage first. No admin rights needed.
Unicode true
!include "MUI2.nsh"
!include "LogicLib.nsh"

!ifndef VERSION
  !define VERSION "0.0.0"
!endif
!ifndef STAGE
  !define STAGE "build\stage"
!endif
!ifndef OUTFILE
  !define OUTFILE "build\Karaoke-LowSpec-Setup.exe"
!endif
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\KaraokeLowSpec"

Name "Karaoke (low-spec)"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\Programs\Karaoke"
InstallDirRegKey HKCU "${UNINST_KEY}" "InstallLocation"
RequestExecutionLevel user
SetCompressor /SOLID lzma
ShowInstDetails show
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "Karaoke (low-spec)"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "FileDescription" "Karaoke low-spec installer"

!define MUI_WELCOMEPAGE_TEXT "This installs the Karaoke game for PCs without a strong graphics card.$\r$\n$\r$\nSongs are imported from hand-made USDB charts (a free usdb.animux.de account is needed; enter it in Settings), or with timed lyrics only when there is no chart. The installer downloads Python and the song importer (about 150 MB), so stay online.$\r$\n$\r$\nSongs are kept in Documents\Karaoke Songs."
!define MUI_FINISHPAGE_RUN "$INSTDIR\Karaoke.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Start Karaoke"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Section "Karaoke"
  SetOutPath "$INSTDIR"
  ; An older installed importer is replaced, not mixed with the new one.
  RMDir /r "$INSTDIR\generator"
  File "${STAGE}\Karaoke.exe"
  File "${STAGE}\install.cfg"
  File "${STAGE}\setup.cmd"
  File "${STAGE}\LICENSE.txt"
  SetOutPath "$INSTDIR\tools"
  File /r "${STAGE}\tools\*.*"
  SetOutPath "$INSTDIR\generator"
  File /r "${STAGE}\generator\*.*"
  SetOutPath "$INSTDIR"

  DetailPrint "Downloading Python and the song importer..."
  nsExec::ExecToLog '"$INSTDIR\setup.cmd"'
  Pop $0
  ${If} $0 != 0
    MessageBox MB_ICONEXCLAMATION|MB_OK "Setting up the song importer failed (code $0). Check the internet connection and run the installer again; the game itself is installed."
  ${EndIf}

  CreateDirectory "$DOCUMENTS\Karaoke Songs"
  CreateShortcut "$DESKTOP\Karaoke.lnk" "$INSTDIR\Karaoke.exe"
  CreateDirectory "$SMPROGRAMS\Karaoke"
  CreateShortcut "$SMPROGRAMS\Karaoke\Karaoke.lnk" "$INSTDIR\Karaoke.exe"
  CreateShortcut "$SMPROGRAMS\Karaoke\Uninstall Karaoke.lnk" "$INSTDIR\Uninstall.exe"

  WriteUninstaller "$INSTDIR\Uninstall.exe"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "Karaoke (low-spec)"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "Karaoke"
  WriteRegStr HKCU "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\Karaoke.exe"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  ; Only what the installer made; songs in Documents stay.
  Delete "$INSTDIR\Karaoke.exe"
  Delete "$INSTDIR\install.cfg"
  Delete "$INSTDIR\setup.cmd"
  Delete "$INSTDIR\LICENSE.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir /r "$INSTDIR\tools"
  RMDir /r "$INSTDIR\generator"
  RMDir /r "$INSTDIR\python"
  RMDir /r "$INSTDIR\uv-cache"
  RMDir "$INSTDIR"
  Delete "$DESKTOP\Karaoke.lnk"
  RMDir /r "$SMPROGRAMS\Karaoke"
  DeleteRegKey HKCU "${UNINST_KEY}"
SectionEnd
