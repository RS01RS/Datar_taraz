; Older builds were installed as "Tazmin Admin" (different install folder).
; Remove only its shortcuts, program files and uninstall entry. User data (Documents, AppData, WebView data) is not touched.
!macro NSIS_HOOK_PREINSTALL
  nsExec::Exec 'taskkill /F /IM "Tazmin Admin.exe"'
  nsExec::Exec 'taskkill /F /IM "tazmin-admin.exe"'
  Delete "$SMPROGRAMS\Tazmin Admin.lnk"
  Delete "$DESKTOP\Tazmin Admin.lnk"
  IfFileExists "$LOCALAPPDATA\Tazmin Admin\uninstall.exe" 0 +2
    RMDir /r "$LOCALAPPDATA\Tazmin Admin"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Tazmin Admin"
!macroend
