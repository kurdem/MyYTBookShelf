# MyYTBookShelf

YouTube-Hörbücher mit **Pinchflat** laden, in **Audiobookshelf (ABS)** verwalten, auf iOS offline hören.
Läuft als Docker Compose in einer Debian-13-VM auf Proxmox VE, die Bibliothek liegt auf einer eigenen Daten-Disk.
Mehrere Benutzer bekommen automatisch ihre eigenen Bücher, über einen Ordner und eine Bibliothek pro Benutzer.

```
proxmox/create-vm.sh      VM anlegen (auf dem PVE-Host)
scripts/bootstrap.sh      Docker, Daten-Disk, Verzeichnisse, Stack starten (im Gast, idempotent)
scripts/update.sh         Images aktualisieren (Cron, sonntags 04:17)
compose/                  docker-compose.yml, .env.example, yt-dlp-Basiskonfiguration
docs/                     Grundsetup im Detail, Toolauswahl, Troubleshooting Reverse Proxy
```

| Doku | Inhalt |
|---|---|
| [docs/grundsetup.md](docs/grundsetup.md) | Pinchflat und ABS im Detail, Mehrbenutzer, iOS |
| [docs/toolauswahl.md](docs/toolauswahl.md) | Geprüfte Alternativen, Entscheidung für Pinchflat + ABS, Proxmox-Varianten |
| [docs/reverse-proxy-zoraxy.md](docs/reverse-proxy-zoraxy.md) | Anleitung Zoraxy vor ABS und Pinchflat (ungetestet) |
| [docs/troubleshooting-reverse-proxy.md](docs/troubleshooting-reverse-proxy.md) | ABS hinter Zoraxy: keine Cover oder Wiedergabe in der iOS-App |

## Aufbau in der VM

| Pfad | Disk | Inhalt |
|---|---|---|
| `/opt/audio-stack` | System | dieses Repo, `compose/.env` (nicht im Git) |
| `/srv/audio/app/pinchflat/config` | System | Pinchflat-DB, `extras/yt-dlp-configs/base-config.txt` |
| `/srv/audio/app/abs/{config,metadata}` | System | ABS-DB, Cover, Backups |
| `/srv/audio/library/youtube/<benutzer>` | **Daten (scsi1)** | Hörbücher je Benutzer. Pinchflat schreibt, ABS liest |

Die Größe der Daten-Disk ist zugleich die harte Obergrenze der Bibliothek. Vergrößern geht mit
`qm resize <vmid> scsi1 +100G`, danach im Gast `resize2fs /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1`.

## Deployment

**Voraussetzungen auf dem PVE-Host**
- Ein Storage mit Content-Typ `snippets`, Standard `local` (Datacenter → Storage → local → Edit → Content).
- Der Public Key für den SSH-Zugang.
- Das Repo muss von der VM aus klonbar sein. Bei einem privaten Repo `REPO_URL` mit Token angeben
  (`https://<token>@github.com/...`, landet im Snippet auf dem PVE-Host) oder das Repo öffentlich machen. Es enthält keine Secrets.

```bash
# auf dem PVE-Host
curl -fsSLO https://raw.githubusercontent.com/kurdem/MyYTBookShelf/main/proxmox/create-vm.sh
chmod +x create-vm.sh
REPO_URL=https://github.com/kurdem/MyYTBookShelf.git \
SSH_KEY_FILE=/root/.ssh/id_ed25519.pub \
VMID=210 DATA_DISK_GB=300 ./create-vm.sh
```

Weitere Variablen stehen im Kopf von `create-vm.sh`: `STORAGE`, `BRIDGE`, `VLAN`, `MEMORY`, `CORES`, `SYS_DISK`, `DATA_BACKUP`, `CIUSER`.

Danach im Gast:
```bash
tail -f /var/log/audio-stack-bootstrap.log
sudo grep PINCHFLAT_PASSWORD /opt/audio-stack/compose/.env
```

**Benutzer festlegen:** In `/opt/audio-stack/compose/.env` z. B. `LIBRARY_USERS=alice,bob,shared` setzen
und `sudo /opt/audio-stack/scripts/bootstrap.sh` erneut ausführen. Das Skript legt die Ordner dann an.

**Ohne Proxmox** (beliebiger Debian-Host): Repo nach `/opt/audio-stack` klonen und `sudo ./scripts/bootstrap.sh` ausführen.
Ohne zweite Disk geht das mit `ALLOW_NO_DATA_DISK=1`, mit anderer Disk über `DATA_DEV=/dev/sdX`.
Eine Disk mit vorhandenem Dateisystem formatiert das Skript nur dann nicht neu, wenn sie das Label `audiolib` trägt.
Jede andere belegte Disk lehnt es mit einem Fehler ab.

## Ersteinrichtung (Kurzfassung, Details in [docs/grundsetup.md](docs/grundsetup.md))

**Pinchflat** `http://<ip>:8945`, je Benutzer:
1. Media Profile „Hörbuch – <Name>“
   - Output path template: `/<benutzer>/{{ title }}/{{ title }} [{{ id }}].{{ ext }}`
   - Preferred Resolution: **Audio Only**
   - Embed metadata: an, Embed thumbnail: an, NFO/Subtitles: aus
2. Je Playlist eine Source: **nicht gelistete** YouTube-Playlist im Format `https://www.youtube.com/playlist?list=<ID>`
   (nicht `watch?v=…&list=…`), Profil des Benutzers, Download Media an, Cookies: Disabled, keine Retention.

**Audiobookshelf** `http://<ip>:13378` (mindestens Version 2.32.2):
1. Admin-Konto anlegen.
2. Je Benutzer eine Library vom Typ Books mit dem Ordner `/audiobooks/youtube/<benutzer>`, dazu `shared` für alle.
3. Je Benutzer ein eigenes Konto. In den Permissions „Access all libraries“ deaktivieren und die eigene Bibliothek plus `shared` freigeben.
4. Titel bei Bedarf per **Match** oder manuell korrigieren. Das ändert nur die Metadaten, nicht die Dateien.

**iOS:** Eine Audiobookshelf-App wie AudioBooth, ShelfPlayer oder Fable Frog installieren, Server eintragen, Bücher herunterladen.

## Betrieb

```bash
cd /opt/audio-stack
git pull && sudo ./scripts/bootstrap.sh   # Änderungen aus dem Repo übernehmen
sudo ./scripts/update.sh                  # Images sofort aktualisieren
docker compose --project-directory compose logs -f
```

## Hinweise
- `--embed-chapters` in `base-config.txt` stellt sicher, dass YouTube-Kapitel in der Datei landen.
  Eigene yt-dlp-Optionen hebeln laut Pinchflat dessen Zusagen zur Medienverwaltung aus, deshalb minimal halten.
- Ein Reverse Proxy für den Zugriff von außen ist nicht Teil des Stacks. Er muss WebSocket für ABS durchreichen,
  siehe [docs/troubleshooting-reverse-proxy.md](docs/troubleshooting-reverse-proxy.md).
- Monitoring ist nicht enthalten (geplant über Home Assistant).
- Status: Syntax ist geprüft (bash, shellcheck, `docker compose config`, Cloud-Init-YAML).
  Ein Lauf auf einem echten Proxmox-Host steht noch aus.
- Rechtliches: Viele Hörbücher auf YouTube sind ohne Rechte hochgeladen. Daraus ist keine Privatkopie zulässig (§ 53 UrhG).
  Außerdem verbieten die YouTube-Nutzungsbedingungen das Herunterladen grundsätzlich.
