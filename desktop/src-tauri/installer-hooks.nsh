; Older builds were installed as "Tazmin Taraz" (different install folder).
; Remove only its shortcuts, program files and uninstall entry. User data (Documents, AppData, WebView data) is not touched.
!macro NSIS_HOOK_PREINSTALL
  nsExec::Exec 'taskkill /F /IM "Tazmin Taraz.exe"'
  nsExec::Exec 'taskkill /F /IM "tazmin-taraz.exe"'
  Delete "$SMPROGRAMS\Tazmin Taraz.lnk"
  Delete "$DESKTOP\Tazmin Taraz.lnk"
  IfFileExists "$LOCALAPPDATA\Tazmin Taraz\uninstall.exe" 0 +2
    RMDir /r "$LOCALAPPDATA\Tazmin Taraz"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Tazmin Taraz"
!macroend
