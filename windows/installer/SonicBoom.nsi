; Sonic Boom's installer: just for this user, no administrator rights. Built by scripts/build.sh.
;
;   %LOCALAPPDATA%\Programs\Sonic Boom\app   the window
;   %LOCALAPPDATA%\Programs\Sonic Boom\bin   boom, on this user's PATH
;
;   Setup.exe /S                        silently, as an update does
;   Setup.exe /S /REOPEN [/BACKGROUND]  and open the app afterwards, whether or not it was replaced
;
; Settings (~\.sonic-boom) and saved keys (Credential Manager) are never touched, also on uninstall.

Unicode true
!include MUI2.nsh
!include WinVer.nsh
!include LogicLib.nsh
!include FileFunc.nsh

!define KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\SonicBoom"
Name "Sonic Boom"
OutFile "${OUT}"
RequestExecutionLevel user
SetCompressor /SOLID lzma
ManifestDPIAware true
BrandingText " "
VIProductVersion "${NUMBERS}.0"
VIAddVersionKey ProductName "Sonic Boom"
VIAddVersionKey FileDescription "Sonic Boom Setup"
VIAddVersionKey FileVersion "${VERSION}"
VIAddVersionKey ProductVersion "${VERSION}"
VIAddVersionKey LegalCopyright "MIT License"

!define MUI_ICON "${ICON}"
!define MUI_UNICON "${ICON}"
!define MUI_WELCOMEPAGE_TEXT "Make your agents talk.$\r$\n$\r$\nThis installs the Sonic Boom window and the boom command, just for you. No administrator password needed."
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_TEXT "Sonic Boom is in the Start menu.$\r$\n$\r$\nTo use boom, open a new terminal window and try:$\r$\n$\r$\nboom $\"Hello$\""
!define MUI_FINISHPAGE_RUN "$INSTDIR\app\SonicBoom.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Open Sonic Boom"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

; Always this folder, so removing it can never remove anything else.
!macro SetFolder
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Sonic Boom"
!macroend

; Asks a running copy to close, and waits up to 5 seconds for it to let go of its files.
!macro CloseApp
  nsExec::Exec 'taskkill /IM SonicBoom.exe'
  Pop $0
  ${For} $1 1 25
    ${IfNot} ${FileExists} "$INSTDIR\app\SonicBoom.exe"
      ${Break}
    ${EndIf}
    ClearErrors
    FileOpen $2 "$INSTDIR\app\SonicBoom.exe" a
    ${IfNot} ${Errors}
      FileClose $2
      ${Break}
    ${EndIf}
    Sleep 200
  ${Next}
!macroend

!macro ReopenIfAsked
  ${GetParameters} $R0
  ClearErrors
  ${GetOptions} $R0 "/REOPEN" $R1
  ${IfNot} ${Errors}
    ClearErrors
    ${GetOptions} $R0 "/BACKGROUND" $R1
    ${If} ${Errors}
      Exec '"$INSTDIR\app\SonicBoom.exe"'
    ${Else}
      Exec '"$INSTDIR\app\SonicBoom.exe" --background'
    ${EndIf}
  ${EndIf}
!macroend

; Moves boom's files one by one: a running boom.exe can be renamed, but not the folder it is in, and
; `boom --update` is itself running then.
!macro MoveBin FROM TO
  CreateDirectory "${TO}"
  ${If} ${FileExists} "${FROM}\boom.exe"
    Rename "${FROM}\boom.exe" "${TO}\boom.exe"
  ${EndIf}
  ${If} ${FileExists} "${FROM}\boom"
    Rename "${FROM}\boom" "${TO}\boom"
  ${EndIf}
!macroend

Function .onInit
  !insertmacro SetFolder
  ${IfNot} ${AtLeastBuild} 22000
    MessageBox MB_ICONSTOP "Sonic Boom needs Windows 11." /SD IDOK
    SetErrorLevel 2
    Quit
  ${EndIf}
FunctionEnd

Function un.onInit
  !insertmacro SetFolder
FunctionEnd

Section
  ; Unpack beside the installed copy first, then swap, so a failure leaves the old copy working.
  RMDir /r "$INSTDIR\new"
  SetOutPath "$INSTDIR\new"
  ClearErrors
  File /r "${PAYLOAD}/*"
  ${If} ${Errors}
    SetOutPath "$TEMP"
    RMDir /r "$INSTDIR\new"
    MessageBox MB_ICONSTOP "Couldn't unpack Sonic Boom. Check that there is enough free space, then try again." /SD IDOK
    SetErrorLevel 2
    Quit
  ${EndIf}
  SetOutPath "$TEMP"

  !insertmacro CloseApp
  RMDir /r "$INSTDIR\old"
  ${If} ${FileExists} "$INSTDIR\old\bin\boom.exe" ; a boom from before the last update, still running
    GetTempFileName $3 "$INSTDIR\old"
    Delete $3
    Rename "$INSTDIR\old\bin\boom.exe" $3
  ${EndIf}
  CreateDirectory "$INSTDIR\old"
  ClearErrors
  ${If} ${FileExists} "$INSTDIR\app\*.*"
    Rename "$INSTDIR\app" "$INSTDIR\old\app"
  ${EndIf}
  !insertmacro MoveBin "$INSTDIR\bin" "$INSTDIR\old\bin"
  Rename "$INSTDIR\new\app" "$INSTDIR\app"
  !insertmacro MoveBin "$INSTDIR\new\bin" "$INSTDIR\bin"
  ${If} ${Errors}
    ; Put back whatever was moved aside.
    ${If} ${FileExists} "$INSTDIR\old\app\*.*"
      RMDir /r "$INSTDIR\app"
      Rename "$INSTDIR\old\app" "$INSTDIR\app"
    ${EndIf}
    ${If} ${FileExists} "$INSTDIR\old\bin\boom.exe"
      Delete "$INSTDIR\bin\boom.exe"
      Delete "$INSTDIR\bin\boom"
      !insertmacro MoveBin "$INSTDIR\old\bin" "$INSTDIR\bin"
    ${EndIf}
    RMDir /r "$INSTDIR\new"
    !insertmacro ReopenIfAsked
    MessageBox MB_ICONSTOP "Sonic Boom or boom is still running, so it couldn't be replaced. Close it and try again." /SD IDOK
    SetErrorLevel 2
    Quit
  ${EndIf}
  RMDir /r "$INSTDIR\new"
  RMDir /r "$INSTDIR\old"

  ; The app edits PATH itself: NSIS cuts off long values, which could destroy someone's PATH.
  ; An update leaves boom off PATH if it was removed in Settings; installing by hand puts it back.
  ${If} ${Silent}
    ExecWait '"$INSTDIR\app\SonicBoom.exe" --keep-on-path "$INSTDIR\bin"' $0
  ${Else}
    ExecWait '"$INSTDIR\app\SonicBoom.exe" --add-to-path "$INSTDIR\bin"' $0
  ${EndIf}
  ${If} $0 != 0
    DetailPrint "Couldn't add boom to PATH; it is in $INSTDIR\bin."
  ${EndIf}
  CreateShortcut "$SMPROGRAMS\Sonic Boom.lnk" "$INSTDIR\app\SonicBoom.exe"

  WriteUninstaller "$INSTDIR\Uninstall.exe"
  WriteRegStr HKCU "${KEY}" DisplayName "Sonic Boom"
  WriteRegStr HKCU "${KEY}" DisplayVersion "${VERSION}"
  WriteRegStr HKCU "${KEY}" DisplayIcon "$INSTDIR\app\SonicBoom.exe"
  WriteRegStr HKCU "${KEY}" Publisher "frank1ebaby"
  WriteRegStr HKCU "${KEY}" URLInfoAbout "https://github.com/frank1ebaby/SonicBoom"
  WriteRegStr HKCU "${KEY}" InstallLocation "$INSTDIR"
  WriteRegStr HKCU "${KEY}" UninstallString '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "${KEY}" QuietUninstallString '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKCU "${KEY}" NoModify 1
  WriteRegDWORD HKCU "${KEY}" NoRepair 1
  WriteRegDWORD HKCU "${KEY}" EstimatedSize ${KILOBYTES}
  !insertmacro ReopenIfAsked
SectionEnd

Section Uninstall
  !insertmacro CloseApp
  ExecWait '"$INSTDIR\app\SonicBoom.exe" --remove-from-path "$INSTDIR\bin"'
  Delete "$SMPROGRAMS\Sonic Boom.lnk"
  RMDir /r "$INSTDIR\app"
  RMDir /r "$INSTDIR\bin"
  RMDir /r "$INSTDIR\old"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKCU "${KEY}"
SectionEnd
