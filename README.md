# MyYTBookShelf

YouTube-Hörbücher mit **Pinchflat** laden, in **Audiobookshelf (ABS)** verwalten, auf iOS offline hören.
Läuft als Docker Compose in einer Debian-13-VM auf Proxmox VE, die Bibliothek liegt auf einer eigenen Daten-Disk.
Mehrere Benutzer bekommen automatisch ihre eigenen Bücher, über einen Ordner und eine Bibliothek pro Benutzer.
Davor steht Caddy als Reverse Proxy mit einem manuell installierten Wildcard-Zertifikat.

```
proxmox/create-vm.sh      VM anlegen (auf dem PVE-Host)
scripts/bootstrap.sh      Docker, Daten-Disk, Verzeichnisse, Stack starten (im Gast, idempotent)
scripts/install-cert.sh   Wildcard-Zertifikat prüfen, installieren, Caddy neu laden
scripts/update.sh         Images aktualisieren (Cron, sonntags 04:17)
compose/                  docker-compose.yml, Caddyfile, .env.example, yt-dlp-Basiskonfiguration
docs/                     Grundsetup, Reverse Proxy, Toolauswahl, Troubleshooting
```

| Doku | Inhalt |
|---|---|
| [docs/grundsetup.md](docs/grundsetup.md) | Pinchflat und ABS im Detail, Mehrbenutzer, iOS |
| [docs/toolauswahl.md](docs/toolauswahl.md) | Geprüfte Alternativen, Entscheidung für Pinchflat + ABS, Proxmox-Varianten |
| [docs/reverse-proxy-caddy.md](docs/reverse-proxy-caddy.md) | Caddy im Stack, Wildcard-Zertifikat installieren und erneuern |
| [docs/reverse-proxy-zoraxy.md](docs/reverse-proxy-zoraxy.md) | Alternative: externer Proxy Zoraxy (ungetestet) |
| [docs/troubleshooting-reverse-proxy.md](docs/troubleshooting-reverse-proxy.md) | iOS-App ohne Cover oder Wiedergabe hinter einem Proxy |

## Aufbau in der VM

| Pfad | Disk | Inhalt |
|---|---|---|
| `/opt/audio-stack` | System | dieses Repo, `compose/.env` (nicht im Git) |
| `/srv/audio/app/pinchflat/config` | System | Pinchflat-DB, `extras/yt-dlp-configs/base-config.txt` |
| `/srv/audio/app/abs/{config,metadata}` | System | ABS-DB, Cover, Backups |
| `/srv/audio/app/caddy/certs` | System | `fullchain.pem`, `privkey.pem`, `notafter.txt` (nicht im Git) |
| `/srv/audio/library/youtube/<benutzer>` | **Daten (scsi1)** | Hörbücher je Benutzer. Pinchflat schreibt, ABS liest |

Die Größe der Daten-Disk ist zugleich die harte Obergrenze der Bibliothek. Vergrößern geht mit
`qm resize <vmid> scsi1 +100G`, danach im Gast `resize2fs /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1`.

## Deployment

**Voraussetzungen auf dem PVE-Host**
- Ein Storage mit Content-Typ `snippets`, Standard `local` (Datacenter → Storage → local → Edit → Content).
- Der Public Key **deines Admin-Rechners** (nicht der des PVE-Hosts), auf den PVE-Host kopiert, z. B. nach `/root/admin-keys.pub`.
  Anmelden geht nur mit diesem Key. SSH-Login per Passwort ist im Debian-Cloud-Image deaktiviert.
- Das Repo muss von der VM aus klonbar sein. Bei einem privaten Repo `REPO_URL` mit Token angeben
  (`https://<token>@github.com/...`, landet im Snippet auf dem PVE-Host) oder das Repo öffentlich machen. Es enthält keine Secrets.

```bash
# auf dem PVE-Host
curl -fsSLO https://raw.githubusercontent.com/kurdem/MyYTBookShelf/main/proxmox/create-vm.sh
chmod +x create-vm.sh
REPO_URL=https://github.com/kurdem/MyYTBookShelf.git \
SSH_KEY_FILE=/root/admin-keys.pub \
VMID=210 DATA_DISK_GB=300 ./create-vm.sh
```

Weitere Variablen stehen im Kopf von `create-vm.sh`: `STORAGE`, `BRIDGE`, `VLAN`, `MEMORY`, `CORES`, `SYS_DISK`, `DATA_BACKUP`, `CIUSER` (Standard `admin`), `CIPASSWORD` (optional, nur für die Konsole).

Danach im Gast:
```bash
tail -f /var/log/audio-stack-bootstrap.log
sudo grep PINCHFLAT_PASSWORD /opt/audio-stack/compose/.env
```

**Konfiguration:** In `/opt/audio-stack/compose/.env` setzen:
- `DOMAIN`: Basisdomain, ergibt `abs.<DOMAIN>` und `pinchflat.<DOMAIN>`
- `ADMIN_NETS`: Netze mit Zugriff auf Pinchflat
- `LIBRARY_USERS`: Benutzerordner, z. B. `alice,bob,shared`

Danach `sudo /opt/audio-stack/scripts/bootstrap.sh` erneut ausführen. Fehlende neue Variablen übernimmt das Skript aus `.env.example`.

**Zertifikat:** Ohne Zertifikat startet Caddy mit einem selbstsignierten Platzhalter. Das echte Wildcard-Zertifikat für `*.<DOMAIN>` installierst du so:
```bash
scp fullchain.pem privkey.pem admin@<vm>:/tmp/
ssh admin@<vm> 'sudo /opt/audio-stack/scripts/install-cert.sh /tmp/fullchain.pem /tmp/privkey.pem && rm -f /tmp/*.pem'
```
Das Skript prüft Schlüsselpaar, SAN und Laufzeit vor dem Tausch und lädt Caddy dann neu. Details: [docs/reverse-proxy-caddy.md](docs/reverse-proxy-caddy.md).

**Ohne Proxmox** (beliebiger Debian-Host): Repo nach `/opt/audio-stack` klonen und `sudo ./scripts/bootstrap.sh` ausführen.
Ohne zweite Disk geht das mit `ALLOW_NO_DATA_DISK=1`, mit anderer Disk über `DATA_DEV=/dev/sdX`.
Eine Disk mit vorhandenem Dateisystem formatiert das Skript nur dann nicht neu, wenn sie das Label `audiolib` trägt.
Jede andere belegte Disk lehnt es mit einem Fehler ab.

### SSH-Anmeldung klappt nicht

```bash
ssh -v admin@<ip>                       # "Permission denied (publickey)" -> falscher oder fehlender Key
qm cloudinit dump <vmid> user           # auf dem PVE-Host: welcher User, welche Keys sind hinterlegt?
```
Key nachtragen: Den Public Key deines Rechners auf den PVE-Host kopieren, dann
`qm set <vmid> --sshkeys /root/admin-keys.pub` und `qm reboot <vmid>`.
Proxmox leitet die Instance-ID aus der Cloud-Init-Konfiguration ab, deshalb wendet cloud-init die Keys beim nächsten Boot neu an *(ungeprüft)*.
Dabei läuft auch `bootstrap.sh` erneut, das ist unkritisch, weil es idempotent ist.
Notzugang über die Konsole: `qm set <vmid> --cipassword '<pw>'`, Neustart, dann `qm terminal <vmid>` (Beenden mit `Ctrl+O`) oder noVNC.

### Proxmox-Konsole bleibt schwarz
VMs, die mit einer älteren Version von `create-vm.sh` angelegt wurden, haben `--vga serial0`. Dort zeigt noVNC nichts, die Ausgabe läuft über die serielle Schnittstelle.
Abhilfe: `qm terminal <vmid>` bzw. in der GUI *Console → xterm.js*, oder `qm set <vmid> --vga std` und die VM neu starten
(Stop/Start, ein Reboot im Gast reicht für Hardware-Änderungen nicht).

## Ersteinrichtung (Kurzfassung, Details in [docs/grundsetup.md](docs/grundsetup.md))

**Pinchflat** `https://pinchflat.<DOMAIN>` (nur aus `ADMIN_NETS`), je Benutzer:
1. Media Profile „Hörbuch – <Name>“
   - Output path template: `/<benutzer>/{{ title }}/{{ title }} [{{ id }}].{{ ext }}`
   - Preferred Resolution: **Audio Only**
   - Embed metadata: an, Embed thumbnail: an, NFO/Subtitles: aus
2. Je Playlist eine Source: **nicht gelistete** YouTube-Playlist im Format `https://www.youtube.com/playlist?list=<ID>`
   (nicht `watch?v=…&list=…`), Profil des Benutzers, Download Media an, Cookies: Disabled, keine Retention.

**Audiobookshelf** `https://abs.<DOMAIN>` (mindestens Version 2.32.2):
1. Admin-Konto anlegen.
2. Je Benutzer eine Library vom Typ Books mit dem Ordner `/audiobooks/youtube/<benutzer>`, dazu `shared` für alle.
3. Je Benutzer ein eigenes Konto. In den Permissions „Access all libraries“ deaktivieren und die eigene Bibliothek plus `shared` freigeben.
4. Titel bei Bedarf per **Match** oder manuell korrigieren. Das ändert nur die Metadaten, nicht die Dateien.

**iOS:** Eine Audiobookshelf-App wie AudioBooth, ShelfPlayer oder Fable Frog installieren, `https://abs.<DOMAIN>` eintragen, Bücher herunterladen.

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
- Caddy erneuert das Wildcard-Zertifikat **nicht** selbst. Rechtzeitig tauschen: Das Ablaufdatum steht in
  `/srv/audio/app/caddy/certs/notafter.txt` und wird bei jedem `bootstrap.sh`-Lauf ausgegeben.
- Nur Caddy veröffentlicht Ports (80/443). ABS und Pinchflat sind nicht direkt erreichbar.
- Monitoring ist nicht enthalten (geplant über Home Assistant).
- Status: Syntax ist geprüft (bash, shellcheck, `docker compose config`, Cloud-Init-YAML), `install-cert.sh` mit Test-Zertifikaten.
  Das Caddyfile ist nicht mit `caddy validate` geprüft.
  Ein Lauf auf einem echten Proxmox-Host steht noch aus.
- Rechtliches: Viele Hörbücher auf YouTube sind ohne Rechte hochgeladen. Daraus ist keine Privatkopie zulässig (§ 53 UrhG).
  Außerdem verbieten die YouTube-Nutzungsbedingungen das Herunterladen grundsätzlich.
