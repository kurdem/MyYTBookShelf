# MyYTBookShelf

YouTube-Hörbücher mit **Pinchflat** laden, in **Audiobookshelf (ABS)** verwalten, auf iOS offline hören.
Läuft als Docker Compose in einer Debian-13-VM auf Proxmox VE, die Bibliothek liegt auf einer eigenen Daten-Disk.
Mehrere Benutzer bekommen automatisch ihre eigenen Bücher, über einen Ordner und eine Bibliothek pro Benutzer.
Davor steht Caddy als Reverse Proxy mit einem manuell installierten Wildcard-Zertifikat.

```
proxmox/create-vm.sh      VM anlegen (auf dem PVE-Host)
scripts/bootstrap.sh      Docker, Daten-Disk, Verzeichnisse, Stack starten (im Gast, idempotent)
scripts/install-cert.sh   Wildcard-Zertifikat prüfen, installieren, Caddy neu laden
scripts/diagnose.sh       Fehlersuche: prüft Container, Proxy, Zertifikat, Bibliothek, Netz in einem Lauf
scripts/update.sh         Images aktualisieren (Cron, sonntags 04:17)
compose/                  docker-compose.yml, Caddyfile, .env.example, yt-dlp-Basiskonfiguration
docs/                     Grundsetup, Reverse Proxy, Toolauswahl, Troubleshooting
```

| Doku | Inhalt |
|---|---|
| [docs/grundsetup.md](docs/grundsetup.md) | Pinchflat und ABS im Detail, Mehrbenutzer, iOS |
| [docs/toolauswahl.md](docs/toolauswahl.md) | Geprüfte Alternativen, Entscheidung für Pinchflat + ABS, Proxmox-Varianten |
| [docs/netzwerk-ip-dns.md](docs/netzwerk-ip-dns.md) | Feste IP, DNS-Server und DNS-Einträge |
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

Der Ablauf hat drei Schritte. Die Konfiguration wird **beim Anlegen** übergeben, dann läuft der Bootstrap in der VM einmal automatisch und vollständig durch.

### Voraussetzungen auf dem PVE-Host
- Ein Storage mit Content-Typ `snippets`, Standard `local` (Datacenter → Storage → local → Edit → Content).
- Der Public Key **deines Admin-Rechners** (nicht der des PVE-Hosts), auf den PVE-Host kopiert, z. B. nach `/root/admin-keys.pub`.
  Anmelden geht nur mit diesem Key. SSH-Login per Passwort ist im Debian-Cloud-Image deaktiviert.
- Das Repo muss von der VM aus klonbar sein. Bei einem privaten Repo `REPO_URL` mit Token angeben
  (`https://<token>@github.com/...`, landet im Snippet auf dem PVE-Host) oder das Repo öffentlich machen. Es enthält keine Secrets.
- DNS-Einträge `<ABS_HOST>.<DOMAIN>` und `<PINCHFLAT_HOST>.<DOMAIN>` (Standard `abs.` und `pinchflat.`) zeigen auf die künftige VM-IP, siehe [docs/netzwerk-ip-dns.md](docs/netzwerk-ip-dns.md).

### 1. VM anlegen (PVE-Host)

```bash
curl -fsSLO https://raw.githubusercontent.com/kurdem/MyYTBookShelf/main/proxmox/create-vm.sh
chmod +x create-vm.sh
REPO_URL=https://github.com/kurdem/MyYTBookShelf.git \
SSH_KEY_FILE=/root/admin-keys.pub \
VMID=210 DATA_DISK_GB=300 \
IPCONFIG="ip=192.168.10.50/24,gw=192.168.10.1" NAMESERVER="192.168.10.1" \
DOMAIN="home.example.de" \
ADMIN_NETS="192.168.10.0/24 100.64.0.0/10" \
LIBRARY_USERS="alice,bob,shared" \
./create-vm.sh
```

| Variable | Pflicht | Bedeutung |
|---|---|---|
| `REPO_URL`, `SSH_KEY_FILE` | ja | Repo und Public Key(s) für den Login |
| `IPCONFIG`, `NAMESERVER`, `SEARCHDOMAIN` | nein | feste IP und DNS, ohne Angabe DHCP, siehe [docs/netzwerk-ip-dns.md](docs/netzwerk-ip-dns.md) |
| `DOMAIN` | empfohlen | Basisdomain, ergibt `<ABS_HOST>.<DOMAIN>` und `<PINCHFLAT_HOST>.<DOMAIN>` |
| `ABS_BIND`, `ABS_PORT` | nein | Direkter HTTP-Port für Audiobookshelf, z. B. für Home Assistant (Standard nur lokal, `127.0.0.1`), nur in `compose/.env` |
| `ABS_HOST`, `PINCHFLAT_HOST` | nein | Hostnamen ohne Domain (Standard `abs`, `pinchflat`), nur in `compose/.env` |
| `ADMIN_NETS` | nein | Netze mit Zugriff auf Pinchflat (Standard: private Netze + `100.64.0.0/10`) |
| `LIBRARY_USERS` | nein | Benutzerordner (Standard: `shared`) |
| `VMID`, `NAME`, `STORAGE`, `BRIDGE`, `VLAN`, `MEMORY`, `CORES`, `SYS_DISK`, `DATA_DISK_GB`, `DATA_BACKUP` | nein | VM-Hardware |
| `CIUSER`, `CIPASSWORD` | nein | Login-User (Standard `admin`), optional Passwort nur für die Konsole |

`DOMAIN`, `ADMIN_NETS` und `LIBRARY_USERS` landen über Cloud-Init in `/etc/audio-stack.env`. Der Bootstrap übernimmt sie beim **ersten** Anlegen der `compose/.env`.

### 2. Bootstrap abwarten (VM, läuft automatisch)

```bash
ssh admin@<vm>
tail -f /var/log/audio-stack-bootstrap.log          # endet mit "fertig." und den URLs
sudo grep PINCHFLAT_PASSWORD /opt/audio-stack/compose/.env
```

### 3. Wildcard-Zertifikat installieren (Admin-Rechner)

Bis dahin läuft Caddy mit einem selbstsignierten Platzhalter.

```bash
scp fullchain.pem privkey.pem admin@<vm>:/tmp/
ssh admin@<vm> 'sudo /opt/audio-stack/scripts/install-cert.sh /tmp/fullchain.pem /tmp/privkey.pem && rm -f /tmp/fullchain.pem /tmp/privkey.pem'
```

Das Skript prüft Schlüsselpaar, SAN und Laufzeit vor dem Tausch und lädt Caddy dann neu. Details: [docs/reverse-proxy-caddy.md](docs/reverse-proxy-caddy.md).

### Fehlersuche

```bash
sudo /opt/audio-stack/scripts/diagnose.sh [ip-eines-problemgeräts] | tee /tmp/diagnose.txt
```
Das Skript ändert nichts und blendet Passwörter aus. Es prüft:
- Container und Konfiguration (auch, ob der Container eine veraltete Version des Caddyfiles nutzt)
- das Zertifikat inklusive der Apple-Vorgaben
- HTTP über Caddy und, falls eingeschaltet, über die direkten Ports
- die Bibliothek: Codecs, Sonderzeichen, Besitzer
- Fehler in den Logs
- optional Ping und MTU zum Problemgerät

### Später ändern

Die `.env` wird nur beim ersten Lauf angelegt, danach ist sie maßgeblich. Für Änderungen gilt:

```bash
sudo nano /opt/audio-stack/compose/.env              # z. B. LIBRARY_USERS um einen Benutzer erweitern
sudo /opt/audio-stack/scripts/bootstrap.sh           # legt Ordner an, startet geänderte Container neu
```

Neue Variablen aus einem Repo-Update (`git pull`) übernimmt `bootstrap.sh` mit ihrem Standardwert aus `.env.example`. Vorhandene Werte bleiben unverändert.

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

**Pinchflat** `https://<PINCHFLAT_HOST>.<DOMAIN>` (nur aus `ADMIN_NETS`), je Benutzer:
1. Media Profile „Hörbuch – <Name>“
   - Output path template: `/<benutzer>/{{ title }}/{{ title }} [{{ id }}].{{ ext }}`
   - Preferred Resolution: **Audio Only**
   - Embed metadata: an, Embed thumbnail: an, NFO/Subtitles: aus
2. Je Playlist eine Source: **nicht gelistete** YouTube-Playlist im Format `https://www.youtube.com/playlist?list=<ID>`
   (nicht `watch?v=…&list=…`), Profil des Benutzers, Download Media an, Cookies: Disabled, keine Retention.

**Audiobookshelf** `https://<ABS_HOST>.<DOMAIN>` (mindestens Version 2.32.2):
1. Admin-Konto anlegen.
2. Je Benutzer eine Library vom Typ Books mit dem Ordner `/audiobooks/youtube/<benutzer>`, dazu `shared` für alle.
3. Je Benutzer ein eigenes Konto. In den Permissions „Access all libraries“ deaktivieren und die eigene Bibliothek plus `shared` freigeben.
4. Titel bei Bedarf per **Match** oder manuell korrigieren. Das ändert nur die Metadaten, nicht die Dateien.

**iOS:** Eine Audiobookshelf-App wie AudioBooth, ShelfPlayer oder Fable Frog installieren, `https://<ABS_HOST>.<DOMAIN>` eintragen, Bücher herunterladen.

## Betrieb

```bash
cd /opt/audio-stack
sudo git pull && sudo ./scripts/bootstrap.sh   # Änderungen aus dem Repo übernehmen
sudo ./scripts/update.sh                  # Images sofort aktualisieren
docker compose --project-directory compose logs -f
```

### Audiobookshelf-API direkt (z. B. für Home Assistant)

Audiobookshelf hat zusätzlich zu Caddy einen HTTP-Port. Standardmäßig ist er nur auf der VM selbst erreichbar (`ABS_BIND=127.0.0.1`).
Für Home Assistant oder andere Systeme im Netz:

```bash
cd /opt/audio-stack
sudo sed -i 's/^ABS_BIND=.*/ABS_BIND=0.0.0.0/' compose/.env
sudo ./scripts/bootstrap.sh
curl -s http://<vm-ip>:13378/status            # von einem anderen Rechner
```

- In Home Assistant als Server `http://<vm-ip>:13378` eintragen. Alternativ geht `https://<ABS_HOST>.<DOMAIN>` über Caddy, das ist dieselbe API, nur verschlüsselt.
- Für die Anmeldung von Home Assistant am besten einen eigenen Benutzer oder API-Key in Audiobookshelf anlegen statt des Admin-Kontos.
- Der Port ist unverschlüsselt und für das ganze Netz offen. Wer nur Home Assistant zulassen will, beschränkt ihn per Firewall auf dessen IP.
- Zurück: `ABS_BIND=127.0.0.1` setzen, `bootstrap.sh` erneut ausführen.

### Pinchflat direkt (nur zur Fehlersuche)

Pinchflat ist nur über Caddy erreichbar und zusätzlich auf `ADMIN_NETS` beschränkt.

```bash
cd /opt/audio-stack
# einschalten: http://<vm-ip>:8945
sudo cp compose/direct-ports.yml compose/docker-compose.override.yml && sudo ./scripts/bootstrap.sh
# ausschalten
sudo rm compose/docker-compose.override.yml && sudo ./scripts/bootstrap.sh
# prüfen
sudo docker ps --format 'table {{.Names}}\t{{.Ports}}'
```

`docker-compose.override.yml` steht in `.gitignore` und wird von `docker compose` automatisch geladen. Solange die Datei existiert, gibt `bootstrap.sh` eine Warnung aus.

## Hinweise
- `--embed-chapters` in `base-config.txt` stellt sicher, dass YouTube-Kapitel in der Datei landen.
  Eigene yt-dlp-Optionen hebeln laut Pinchflat dessen Zusagen zur Medienverwaltung aus, deshalb minimal halten.
- Caddy erneuert das Wildcard-Zertifikat **nicht** selbst. Rechtzeitig tauschen: Das Ablaufdatum steht in
  `/srv/audio/app/caddy/certs/notafter.txt` und wird bei jedem `bootstrap.sh`-Lauf ausgegeben.
- Ports: Caddy 80/443. Audiobookshelf zusätzlich auf 13378, standardmäßig nur lokal (`ABS_BIND`). Pinchflat nur über Caddy.
  Siehe die Abschnitte „Audiobookshelf-API direkt“ und „Pinchflat direkt“.
- Hostnamen und Ports stehen in `compose/.env`, nicht im Caddyfile. Ein lokal geändertes Caddyfile blockiert `git pull`.
- Monitoring ist nicht enthalten (geplant über Home Assistant).
- Status: Syntax ist geprüft (bash, shellcheck, `docker compose config`, Cloud-Init-YAML), `install-cert.sh` mit Test-Zertifikaten.
  Das Caddyfile ist nicht mit `caddy validate` geprüft.
  Ein Lauf auf einem echten Proxmox-Host steht noch aus.
- Rechtliches: Viele Hörbücher auf YouTube sind ohne Rechte hochgeladen. Daraus ist keine Privatkopie zulässig (§ 53 UrhG).
  Außerdem verbieten die YouTube-Nutzungsbedingungen das Herunterladen grundsätzlich.
