# Grundsetup: Pinchflat + Audiobookshelf

Stand: 2026-11-28. Punkte, die in Doku oder Quellcode nicht bestätigt sind, sind mit *(ungeprüft)* markiert.

**Ziel:** Hörbücher von YouTube automatisch als Audio laden, in Audiobookshelf (ABS) verwalten und auf iOS offline hören.

**Architektur:** Pinchflat überwacht nicht gelistete YouTube-Playlists und lädt neue Videos als m4a.
Die Dateien landen in einem Verzeichnis, das ABS als Bibliothek einbindet (gemeinsames Volume).
Auf iOS läuft eine ABS-App.

```
YouTube-Playlist (je Benutzer) ──► Pinchflat ──► /srv/audio/library/youtube/<benutzer>/<Titel>/…m4a
                                                        │
                                                        ▼
                               Audiobookshelf (Bibliothek je Benutzer) ──► iOS-App (offline)
```

Die Installation erledigen `proxmox/create-vm.sh` und `scripts/bootstrap.sh`, siehe [README](../README.md).
Hier steht die Konfiguration in den Web-Oberflächen und warum sie so aussieht.

## 1. Verzeichnisse und Rechte

| Host-Pfad (VM) | Container | Zweck |
|---|---|---|
| `/srv/audio/app/pinchflat/config` | Pinchflat `/config` | DB, Cookies, yt-dlp-Configs |
| `/srv/audio/app/abs/config` | ABS `/config` | SQLite-DB |
| `/srv/audio/app/abs/metadata` | ABS `/metadata` | Cover, Logs, Backups |
| `/srv/audio/library/youtube` | Pinchflat `/downloads` **und** ABS `/audiobooks/youtube` | Hörbücher |
| `/srv/audio/app/caddy/certs` | Caddy `/certs` (ro) | Wildcard-Zertifikat, siehe [reverse-proxy-caddy.md](reverse-proxy-caddy.md) |

Beide Container laufen als UID/GID 1000 (`user:` in Compose). Pinchflat rät selbst davon ab, den Container als root zu betreiben.
Ob `user:` bei Pinchflat sauber funktioniert, ist in dessen README nicht dokumentiert *(ungeprüft)*. Falls nicht, entfernst du
die Zeile und gibst das Verzeichnis per `chown` der UID, mit der der Container tatsächlich läuft.

`YT_DLP_WORKER_CONCURRENCY=1`: von Pinchflat empfohlen, wenn YouTube die IP drosselt (Standard: 2).

## 2. YouTube-Playlists

- Pinchflat ist für Kanäle und Playlists gebaut, nicht für einzelne Videos. Offizieller Weg laut FAQ: eine
  **nicht gelistete** Playlist anlegen, Hörbücher hinzufügen und die Playlist als Quelle eintragen.
- **Nicht gelistet, nicht privat:** Eine private Playlist bräuchte Cookies. Davon rät die Pinchflat-Doku derzeit ab,
  weil YouTube-Cookies laut yt-dlp zu IP-Sperren führen können.
- **URL-Format:** Pinchflat akzeptiert nur die reine Playlist-URL:

  ```
  https://www.youtube.com/playlist?list=<PLAYLIST-ID>
  ```

  Eine URL der Form `watch?v=…&list=…` lehnt Pinchflat mit „must be a channel or playlist URL“ ab.
  Die ID ist alles nach `list=` bis zum nächsten `&`. Alternativ: Playlist-Seite öffnen → Teilen → Link kopieren.

## 3. Pinchflat: Medienprofil (je Benutzer)

Media Profiles → New, z. B. „Hörbuch – Alice“:

| Option | Wert | Grund |
|---|---|---|
| Output path template | `/alice/{{ title }}/{{ title }} [{{ id }}].{{ ext }}` | Ordner je Benutzer, darin ein Ordner pro Buch, so erkennt ABS jedes Buch einzeln |
| Preferred Resolution | Audio Only | lädt die beste verfügbare m4a-Datei |
| Embed metadata | an | Titel, Beschreibung und Kapitel in der Datei |
| Embed thumbnail | an | ABS übernimmt das eingebettete Cover |
| Download thumbnail | optional an | Bild zusätzlich als Datei im Buchordner |
| NFO / Subtitles | aus | für ABS nicht nötig |

Zum Template:
- `{{ … }}` sind yt-dlp-Felder. Laut Quellcode (`output_path_builder.ex`) behandelt Pinchflat jeden Bezeichner,
  den es nicht selbst definiert, als yt-dlp-Feld `%(…)S`.
- Der Pfad ist relativ zu `/downloads` *(ungeprüft, entspricht dem Standard-Template)*.
- Die Ebene Kanal/Autor ist bewusst weggelassen. ABS leitet den Autor aus `Autor/Titel/` ab, der YouTube-Kanal ist aber fast nie der Autor.
  Deshalb liegt direkt unter dem Benutzerordner der Buchordner.

## 4. Kapitel absichern

`bootstrap.sh` schreibt `--embed-chapters` nach
`/srv/audio/app/pinchflat/config/extras/yt-dlp-configs/base-config.txt`, Quelle im Repo: `compose/pinchflat/base-config.txt`.

- Nur für ein Profil: `media-profile-<ID>-config.txt` im selben Ordner.
  Vorrang: Media Item > Source > Media Profile > base config.
- Laut Pinchflat gelten keine Zusagen mehr zur Medienverwaltung, sobald eigene Optionen gesetzt sind. Deshalb minimal halten.

## 5. Pinchflat: Quellen

Sources → New, **eine Quelle je Playlist**:

- **URL:** Playlist-URL aus Abschnitt 2
- **Media Profile:** das Profil des Benutzers
- **Download Media:** an
- **Index-Intervall:** z. B. stündlich
- **Cookie Behaviour:** Disabled
- Keine Retention bzw. automatische Löschung setzen

Ablauf: Video zur Playlist hinzufügen → Pinchflat indexiert → lädt das Audio → Ablage in `library/youtube/<benutzer>/<Titel>/`.

## 6. Mehrere Benutzer

Pinchflat kann keine Tags für ABS setzen, bestimmt aber den Ablageort. Die Trennung läuft deshalb über
**einen Ordner und eine Bibliothek pro Benutzer**. Die Zuordnung ist damit vollautomatisch: Ein Video in Alices Playlist landet nur bei Alice.

```
/srv/audio/library/youtube/
├── alice/<Titel>/…
├── bob/<Titel>/…
└── shared/<Titel>/…      ← für alle
```

1. Benutzer in `compose/.env` eintragen: `LIBRARY_USERS=alice,bob,shared`. Danach `bootstrap.sh` erneut ausführen, es legt die Ordner an.
2. **Pinchflat:** je Benutzer ein Profil (Abschnitt 3) und dessen Playlists als Quellen (Abschnitt 5). Für `shared` ebenso eine eigene Playlist mit Profil.
3. **ABS:** je Benutzer eine Library vom Typ Books mit dem Ordner `/audiobooks/youtube/<benutzer>`, dazu `shared`.
4. **ABS-Konten:** je Person ein eigenes Konto. Geteilte Konten sind nicht vorgesehen und machen Probleme bei gleichzeitigem Hören.
5. **ABS-Rechte:** Settings → Users → Permissions: „Access all libraries“ deaktivieren und die eigene Bibliothek plus `shared` freigeben.

Zu beachten:
- **Doppelte Downloads:** Steht dasselbe Video in den Playlists von zwei Benutzern, lädt Pinchflat es zweimal, einmal in jeden Ordner.
  Gemeinsame Bücher gehören deshalb in die Playlist für `shared`.
- **Mindestversion:** ABS ab **2.32.2** verwenden. Davor lieferten die Endpunkte für Sammlungen Daten aus Bibliotheken,
  die für den Benutzer gesperrt sind (CVE-2026-42884).
- **Alternative Tags:** ABS kann den Zugriff auch über Tags beschränken, auf Wunsch umgekehrt. Pinchflat setzt diese Tags aber nicht,
  dafür bräuchte es ein eigenes Skript über die ABS-API *(ungeprüft)*. Laut ABS-Doku kann die Beschränkung per Tag große Bibliotheken
  außerdem verlangsamen. Tags lohnen sich nur, wenn mehrere Benutzer dieselben Bücher ohne doppelten Download sehen sollen.

## 7. Audiobookshelf

1. `https://abs.<DOMAIN>` öffnen und das Admin-Konto (Root) anlegen.
2. Bibliotheken und Benutzer wie in Abschnitt 6.
3. Ordner-Watcher aktiv lassen, dann erscheinen neue Downloads automatisch.
4. Titel nacharbeiten: YouTube-Titel sind oft unsauber („Hörbuch komplett – Autor – Titel“). Mit **Match** (Audible, Google Books usw.)
   oder manueller Bearbeitung Autor, Serie und Cover setzen. Das ändert nur die Metadaten in ABS, nicht die Dateien.

*(ungeprüft)* Falls ABS halbfertige Downloads einliest: nach dem Download neu scannen (Library → Scan).

## 8. iOS

- Eine ABS-App installieren, z. B. AudioBooth (kostenlos, In-App-Käufe, Apple-Watch-App), ShelfPlayer (kostenpflichtig, iOS 26+)
  oder Fable Frog (CarPlay, Admin-Funktionen).
- Server-URL und Zugangsdaten eintragen, Buch öffnen und herunterladen. Der Hörfortschritt wird synchronisiert, sobald der Server wieder erreichbar ist.
- Zugriff über den Caddy im Stack ([reverse-proxy-caddy.md](reverse-proxy-caddy.md)), von außen per VPN (z. B. NetBird) oder Portweiterleitung 443.
  Probleme mit Cover oder Wiedergabe: [troubleshooting-reverse-proxy.md](troubleshooting-reverse-proxy.md).

## 9. Erster Test

Vor dem Befüllen der Playlists ein einzelnes Video mit Kapiteln durchlaufen lassen und in ABS prüfen:
Ordner- und Dateiname, Dateirechte (UID 1000), Cover, Kapitel.

## 10. Rechtlicher Hinweis

Ein großer Teil der Hörbücher auf YouTube ist ohne Erlaubnis der Rechteinhaber hochgeladen. Von offensichtlich rechtswidrig
veröffentlichten Vorlagen ist keine Privatkopie erlaubt (§ 53 UrhG). Außerdem verbieten die YouTube-Nutzungsbedingungen das Herunterladen grundsätzlich.

## Quellen

- [Pinchflat – README](https://github.com/kieraneglin/pinchflat)
- [Pinchflat Wiki – FAQ](https://github.com/kieraneglin/pinchflat/wiki/Frequently-Asked-Questions)
- [Pinchflat Wiki – Custom yt-dlp options](https://github.com/kieraneglin/pinchflat/wiki/%5BAdvanced%5D-Custom-yt%E2%80%90dlp-options)
- [Pinchflat Wiki – YouTube Cookies](https://github.com/kieraneglin/pinchflat/wiki/YouTube-Cookies)
- [Pinchflat – output_path_builder.ex](https://github.com/kieraneglin/pinchflat/blob/master/lib/pinchflat/downloading/output_path_builder.ex)
- [Audiobookshelf – Docker-Installation](https://audiobookshelf.org/docs/documentation/install/docker)
- [Audiobookshelf – User Management](https://docs.audiobookshelf.org/docs/documentation/server-management/user-management)
- [CVE-2026-42884](https://osv.dev/vulnerability/CVE-2026-42884)
