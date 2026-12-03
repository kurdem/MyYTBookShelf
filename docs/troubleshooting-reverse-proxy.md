# Troubleshooting: ABS hinter Zoraxy, iOS-App ohne Cover und Wiedergabe

Stand: 2026-12-03.

## Gelöster Fall (2026-12-03): widersprüchliches DNS

**Symptom:** iPhone und iPad konnten sich in AudioBooth anmelden, hatten aber keine Cover und keine Wiedergabe.
Safari auf dem iPad hing schon bei der Anmeldung. Der Mac lief einwandfrei. Unter Zoraxy und unter Caddy war das Bild identisch.
Mit `http://<vm-ip>:13378` funktionierte alles.

**Ursache:** Der interne DNS hatte für `audio.intern.example.de` nur einen A-Eintrag. AAAA-Anfragen leitete er an den öffentlichen DNS weiter,
und dort lieferte ein Wildcard-CNAME `*.intern.example.de → vpn.extern.example.de` eine andere Antwort.
iOS fragt A und AAAA parallel ab und speichert den CNAME. Dadurch ging ein Teil der Verbindungen nicht zur VM.
Im Zugriffslog von Caddy fehlten diese Anfragen deshalb komplett.

```bash
dig +short A    audio.intern.example.de @<interner-dns>   # <vm-ip>
dig +short AAAA audio.intern.example.de @<interner-dns>   # vpn.extern.example.de.  <- Widerspruch
```

**Lösung:** Die Zone `intern.example.de` auf dem internen DNS so angelegt, dass er sie vollständig selbst beantwortet, und den öffentlichen Wildcard-CNAME gelöscht.
Die AAAA-Abfrage liefert jetzt nichts mehr. Danach den DNS-Cache auf den iOS-Geräten leeren (Flugmodus an/aus).

**Merke:** Funktionieren der direkte Port und der Mac, iOS über den Namen aber nicht, zuerst A **und** AAAA des Namens prüfen, am internen und am öffentlichen DNS.

## Allgemeine Prüfschritte

**Zuerst:** `sudo /opt/audio-stack/scripts/diagnose.sh <ip-des-problemgeräts>` ausführen. Das Skript prüft die Punkte unten automatisch.

**Schnelltest Proxy oder nicht:** Direkte Ports zuschalten (`cp compose/direct-ports.yml compose/docker-compose.override.yml && sudo ./scripts/bootstrap.sh`), dann in der App bzw. in Safari `http://<vm-ip>:13378` statt der HTTPS-Adresse verwenden. Danach wieder abschalten.
- Geht es direkt, liegt die Ursache bei Proxy oder Zertifikat.
- Geht es auch direkt nicht, liegt sie im Netz (DNS, Routing, MTU) oder beim Gerät.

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
- Apple-Vorgaben für TLS-Serverzertifikate (iOS 13+/macOS 10.15+), auch bei eigener CA:
  RSA ≥ 2048 Bit, SHA-2-Signatur, Hostname im **SAN** (den CN allein ignoriert iOS), EKU **serverAuth**,
  Laufzeit **≤ 825 Tage**. Verstößt das Zertifikat dagegen, lehnt iOS es ab.
- Typisches Bild bei fehlendem Vertrauen: Die Anmeldung in der App klappt, wenn die App Zertifikatsfehler zulässt. Cover und Audio laden aber über eigene Verbindungen (Bild-Loader, AVPlayer), die das nicht tun.
  Solche fehlgeschlagenen TLS-Handshakes tauchen im Zugriffslog von Caddy **nicht** auf. *(Erklärung plausibel, nicht für AudioBooth geprüft)*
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
