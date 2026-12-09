; Explorer's right-click menu on a folder, and on a folder's background, gets "Open with Process Code".
; Installed for this user only (HKCU), as the app is, and removed with it.

!macro NSIS_HOOK_POSTINSTALL
  WriteRegStr HKCU "Software\Classes\Directory\shell\ProcessCode" "" "Open with Process Code"
  WriteRegStr HKCU "Software\Classes\Directory\shell\ProcessCode" "Icon" '"$INSTDIR\ProcessCode.exe"'
  WriteRegStr HKCU "Software\Classes\Directory\shell\ProcessCode\command" "" '"$INSTDIR\ProcessCode.exe" "%V"'
  WriteRegStr HKCU "Software\Classes\Directory\Background\shell\ProcessCode" "" "Open with Process Code"
  WriteRegStr HKCU "Software\Classes\Directory\Background\shell\ProcessCode" "Icon" '"$INSTDIR\ProcessCode.exe"'
  WriteRegStr HKCU "Software\Classes\Directory\Background\shell\ProcessCode\command" "" '"$INSTDIR\ProcessCode.exe" "%V"'
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  DeleteRegKey HKCU "Software\Classes\Directory\shell\ProcessCode"
  DeleteRegKey HKCU "Software\Classes\Directory\Background\shell\ProcessCode"
!macroend
