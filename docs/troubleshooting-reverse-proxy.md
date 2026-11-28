# Troubleshooting: ABS hinter Zoraxy, iOS-App ohne Cover und Wiedergabe

Stand: 2026-11-28. **Status: zurückgestellt.**

**Symptom:** Über den Web-Client läuft die Wiedergabe. In der iOS-App AudioBooth gibt es keine Thumbnails und nichts lässt sich abspielen.

**Einschätzung:** Wenn die Anmeldung klappt, Cover und Wiedergabe in der App aber ausfallen, liegt es meist am Reverse Proxy
oder am Zertifikat. Die Ursache ist nicht sicher benannt. Die Schritte grenzen sie in dieser Reihenfolge ein.

## 1. Proxy als Ursache bestätigen

- In der App testweise direkt `http://<Server-IP>:13378` eintragen, also ohne Zoraxy.
  Funktioniert es → Zoraxy ist die Ursache. Funktioniert es nicht → Problem in ABS oder der App.
- Auf dem iPhone in Safari über die Proxy-URL abspielen. Geht es dort, aber nicht in der App, eher Schritt 3 oder 4.

## 2. Zoraxy-Einstellungen für den Host

- **WebSocket:** ABS braucht zwingend eine WebSocket-Verbindung. Die Weiterleitung darf für den Proxy-Eintrag nicht deaktiviert sein
  (wo die Option in der jeweiligen Zoraxy-Version sitzt, ist nicht geprüft).
- **Basic Auth, Access Rules oder SSO in Zoraxy** für diesen Host abschalten. ABS meldet die App selbst per Token an.
  Hinter einem Proxy mit Auth-Middleware hatte die ABS-App dokumentiert Probleme, weil sie keine eigenen Header mitschicken konnte.
- Eigene Subdomain nutzen, keinen Unterpfad. Ein Unterpfad wird nur als `/audiobookshelf` unterstützt.

## 3. Zertifikat (häufigste Ursache bei iOS-Apps)

- Bei einem Zertifikat der internen CA oder einem selbstsignierten Zertifikat muss die Root-CA auf dem iPhone ausdrücklich vertraut werden.
  Das Profil zu installieren allein reicht nicht:
  **Einstellungen → Allgemein → Info → Zertifikatsvertrauenseinstellungen → Root-CA aktivieren.**
- Der vollständige Hostname muss im SAN stehen. Den CN allein ignoriert iOS.
- Ein Let's-Encrypt-Zertifikat über Zoraxy (ACME) erspart diesen Schritt.
- **TLS-Version:** In einem ähnlichen Fall bei Plex führte eine erzwungene Mindestversion TLS 1.3 zu einem fehlgeschlagenen Handshake.
  In Zoraxy probehalber TLS 1.2 als Minimum setzen.

## 4. Server-URL in der App

- Exakt `https://abs.<domain>` eintragen, ohne Pfad und ohne Port, und ohne dass eine Weiterleitung von http auf https nötig ist.
  Bei Weiterleitungen gehen Auth-Header unter Umständen verloren *(für AudioBooth ungeprüft)*.

## 5. Logs prüfen, während in der App ein Cover lädt

- Zoraxy-Log: Kommen die Anfragen an? Wenn nein, scheitert vermutlich TLS oder DNS.
- `docker logs -f audiobookshelf`: 401 → Authentifizierung oder Header, 404 → Pfade.

## Quellen

- [Audiobookshelf – README, Reverse Proxy](https://github.com/advplyr/audiobookshelf)
- [Audiobookshelf Issue #241 – WebSocket](https://github.com/advplyr/audiobookshelf/issues/241)
- [audiobookshelf-app Issue #254 – Proxy mit Auth-Middleware](https://github.com/advplyr/audiobookshelf-app/issues/254)
- [Plex Forum – iOS-Wiedergabe hinter Proxy (TLS 1.3)](https://forums.plex.tv/t/plex-ios-app-playback-issues-through-proxy/889010)
