; Installer hooks (docs/desktop.md, docs/desktop-updates.md).
;
; Everything here stays inside $INSTDIR. Nothing touches
; %APPDATA%\com.annamithra.pos (settings, printer.json), the WebView2 profile
; in %LOCALAPPDATA%\com.annamithra.pos (sign-in, open carts), the .env next to
; the .exe, desktop-error.log or the logs folder.

!macro NSIS_HOOK_PREINSTALL
  ; 1. The Node sidecar. The template's running-app check (after this hook)
  ;    closes only the main .exe, and a still-running node.exe would lock
  ;    itself and the server files. The Restart Manager closes only processes
  ;    holding THIS install's node.exe, never other Node programs. The update
  ;    path has already stopped it (src/lib.rs stop_server); this covers a
  ;    manual install over a running till.
  ${If} ${FileExists} "$INSTDIR\node.exe"
    !insertmacro RestartManager_ShutdownFile "$INSTDIR\node.exe" $0
  ${EndIf}

  ; 2. Builds up to 0.5.2 wrote the server log inside resources\server, which
  ;    step 3 removes. Keep those logs in $INSTDIR\logs, never overwriting one.
  CreateDirectory "$INSTDIR\logs"
  ${If} ${FileExists} "$INSTDIR\resources\server\next-server.log"
  ${AndIfNot} ${FileExists} "$INSTDIR\logs\legacy-next-server.log"
    Rename "$INSTDIR\resources\server\next-server.log" "$INSTDIR\logs\legacy-next-server.log"
  ${EndIf}
  ${If} ${FileExists} "$INSTDIR\resources\server\next-server.previous.log"
  ${AndIfNot} ${FileExists} "$INSTDIR\logs\legacy-next-server.previous.log"
    Rename "$INSTDIR\resources\server\next-server.previous.log" "$INSTDIR\logs\legacy-next-server.previous.log"
  ${EndIf}

  ; 3. Builds up to 0.2.1 turned node_modules entries into junctions at first
  ;    launch. Copying a new build over them writes through links whose
  ;    targets are gone, and the server then cannot find `next`. Start from an
  ;    empty server folder on every install.
  RMDir /r "$INSTDIR\resources\server"
!macroend
