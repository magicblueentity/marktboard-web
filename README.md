# Yahoo Aktienkurse Website (HTML/CSS/JS) für Herr Eschborn

## Struktur
- frontend/
  - index.html (Übersicht)
  - detail.html (Einzelansicht)
  - assets/
    - css/styles.css
    - js/api.js
    - js/main.js
    - js/detail.js
- server.ps1 (lokaler Server + Yahoo-Proxy)

## Start (wichtig)
1. In PowerShell im Projektordner starten:
   `powershell -ExecutionPolicy Bypass -File .\server.ps1` - Ja, man muss tatsächlich das System bypassen. Sorry ;)
2. Dann im Browser öffnen:
   `http://localhost:8080`

Ohne lokalen Server kann Yahoo im Browser wegen CORS-Berechtigungen blockiert werden.
Deshalb empfehle ich, diesen simplen Weg zu gehen. Spart Zeit, spart Geld.
