#!/usr/bin/env bash
# Richtet Pinchflat + Audiobookshelf auf einem frischen Debian 12/13 ein.
# Idempotent: kann erneut ausgeführt werden (z. B. nach git pull).
#
# Aufruf (als root):  ./scripts/bootstrap.sh
#
# Variablen (optional, per Umgebung):
#   DATA_DEV            Block-Device der Daten-Disk
#                       (Default: Proxmox scsi1 -> /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1)
#   ALLOW_NO_DATA_DISK  =1: ohne separate Daten-Disk fortfahren (Bibliothek liegt dann auf der System-Disk)
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_DIR="$REPO_DIR/compose"
DATA_DEV="${DATA_DEV:-/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1}"
DATA_LABEL="audiolib"
SEED_FILE="${SEED_FILE:-/etc/audio-stack.env}"   # von create-vm.sh per Cloud-Init geschrieben

log() { echo "[bootstrap] $*"; }
die() { echo "[bootstrap] FEHLER: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "bitte als root ausführen"

# --- 1. .env anlegen (einmalig, Passwort generieren) -------------------------
if [[ ! -f "$COMPOSE_DIR/.env" ]]; then
  # kein "tr </dev/urandom | head": unter pipefail bricht das per SIGPIPE ab
  pw="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  sed "s/^PINCHFLAT_PASSWORD=.*/PINCHFLAT_PASSWORD=${pw}/" "$COMPOSE_DIR/.env.example" > "$COMPOSE_DIR/.env"
  chmod 600 "$COMPOSE_DIR/.env"
  # Werte aus create-vm.sh (DOMAIN, ADMIN_NETS, LIBRARY_USERS) übernehmen, nur beim ersten Anlegen
  if [[ -f "$SEED_FILE" ]]; then
    while IFS= read -r line; do
      line="${line#"${line%%[![:space:]]*}"}"
      [[ "$line" =~ ^([A-Z_][A-Z0-9_]*)= ]] || continue
      sed -i "/^${BASH_REMATCH[1]}=/d" "$COMPOSE_DIR/.env"
      echo "$line" >> "$COMPOSE_DIR/.env"
      log ".env aus $SEED_FILE: ${BASH_REMATCH[1]}"
    done < "$SEED_FILE"
  fi
  log ".env erzeugt (Pinchflat-Passwort steht in $COMPOSE_DIR/.env)"
fi
# neue Variablen aus .env.example in bestehende .env übernehmen (Werte bleiben unangetastet)
while IFS= read -r line; do
  [[ "$line" =~ ^([A-Z_][A-Z0-9_]*)= ]] || continue
  grep -q "^${BASH_REMATCH[1]}=" "$COMPOSE_DIR/.env" || { echo "$line" >> "$COMPOSE_DIR/.env"; log ".env ergänzt: ${BASH_REMATCH[1]}"; }
done < "$COMPOSE_DIR/.env.example"
set -a; . "$COMPOSE_DIR/.env"; set +a
: "${APP_ROOT:?}" "${LIBRARY_ROOT:?}" "${PUID:?}" "${PGID:?}" "${DOMAIN:?}" "${ADMIN_NETS:?}"
[[ "$DOMAIN" == "example.com" ]] && log "WARNUNG: DOMAIN in $COMPOSE_DIR/.env ist noch example.com"

# --- 2. Docker CE aus dem offiziellen Repo -----------------------------------
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  log "installiere Docker CE"
  apt-get update -q
  apt-get install -y -q ca-certificates curl
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -q
  apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
fi

command -v openssl >/dev/null || apt-get install -y -q openssl

# --- 3. Daten-Disk formatieren (nur wenn leer) und mounten -------------------
mkdir -p "$LIBRARY_ROOT"
if mountpoint -q "$LIBRARY_ROOT"; then
  log "$LIBRARY_ROOT ist bereits gemountet"
elif [[ -b "$DATA_DEV" ]]; then
  if [[ -z "$(blkid -o value -s TYPE "$DATA_DEV" 2>/dev/null || true)" ]] \
     && [[ "$(lsblk -nro NAME "$DATA_DEV" | wc -l)" -eq 1 ]]; then
    log "Daten-Disk $DATA_DEV ist leer -> ext4 mit Label $DATA_LABEL"
    mkfs.ext4 -q -L "$DATA_LABEL" "$DATA_DEV"
  fi
  label="$(blkid -o value -s LABEL "$DATA_DEV" 2>/dev/null || true)"
  [[ "$label" == "$DATA_LABEL" ]] || die "$DATA_DEV hat ein Dateisystem ohne Label '$DATA_LABEL' - wird nicht angefasst"
  grep -q "LABEL=$DATA_LABEL" /etc/fstab || \
    echo "LABEL=$DATA_LABEL $LIBRARY_ROOT ext4 defaults,nofail 0 2" >> /etc/fstab
  systemctl daemon-reload
  mount "$LIBRARY_ROOT"
  log "Daten-Disk gemountet auf $LIBRARY_ROOT"
elif [[ "${ALLOW_NO_DATA_DISK:-0}" == "1" ]]; then
  log "WARNUNG: keine Daten-Disk ($DATA_DEV) - Bibliothek liegt auf der System-Disk"
else
  die "Daten-Disk $DATA_DEV nicht gefunden (ALLOW_NO_DATA_DISK=1 zum Übergehen)"
fi

# --- 4. Verzeichnisse und Rechte --------------------------------------------
mkdir -p "$APP_ROOT"/pinchflat/config/extras/yt-dlp-configs \
         "$APP_ROOT"/abs/{config,metadata} \
         "$LIBRARY_ROOT"/youtube

# Benutzer-Ordner (LIBRARY_USERS=alice,bob,shared); bestehende .env ohne Variable -> nur "shared"
IFS=',' read -r -a lib_users <<< "${LIBRARY_USERS:-shared}"
for u in "${lib_users[@]}"; do
  u="$(echo "$u" | tr -d '[:space:]')"
  [[ -z "$u" ]] && continue
  [[ "$u" =~ ^[a-z0-9_-]+$ ]] || die "ungültiger Benutzerordner '$u' (erlaubt: a-z 0-9 _ -)"
  mkdir -p "$LIBRARY_ROOT/youtube/$u"
  log "Bibliotheksordner: $LIBRARY_ROOT/youtube/$u  (ABS: /audiobooks/youtube/$u)"
done

# yt-dlp-Basiskonfiguration: Zeilen aus dem Repo ergänzen, vorhandene nicht überschreiben
base_cfg="$APP_ROOT/pinchflat/config/extras/yt-dlp-configs/base-config.txt"
touch "$base_cfg"
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  grep -qxF -- "$line" "$base_cfg" || echo "$line" >> "$base_cfg"
done < "$COMPOSE_DIR/pinchflat/base-config.txt"

chown -R "$PUID:$PGID" "$APP_ROOT"/pinchflat "$APP_ROOT"/abs "$LIBRARY_ROOT"

# Caddy: Verzeichnisse (root) und Platzhalter-Zertifikat, bis das echte per install-cert.sh kommt
cert_dir="$APP_ROOT/caddy/certs"
mkdir -p "$cert_dir" "$APP_ROOT"/caddy/{data,config}
chmod 700 "$cert_dir"
if [[ ! -s "$cert_dir/fullchain.pem" || ! -s "$cert_dir/privkey.pem" ]]; then
  log "kein Zertifikat in $cert_dir -> selbstsigniertes Platzhalter-Zertifikat für *.$DOMAIN (30 Tage)"
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=*.$DOMAIN" \
    -addext "subjectAltName=DNS:*.$DOMAIN,DNS:$DOMAIN" \
    -keyout "$cert_dir/privkey.pem" -out "$cert_dir/fullchain.pem" 2>/dev/null
  chmod 600 "$cert_dir/privkey.pem"
  log "WARNUNG: echtes Wildcard-Zertifikat installieren: $REPO_DIR/scripts/install-cert.sh <fullchain.pem> <privkey.pem>"
fi

# --- 5. Stack starten ---------------------------------------------------------
docker compose --project-directory "$COMPOSE_DIR" pull -q
docker compose --project-directory "$COMPOSE_DIR" up -d --remove-orphans
# Caddyfile-Änderungen (z. B. nach git pull) übernehmen; Container läuft bereits
sleep 3
docker exec caddy caddy reload --config /etc/caddy/Caddyfile --force >/dev/null 2>&1 \
  || log "WARNUNG: caddy reload fehlgeschlagen - prüfen mit: docker logs caddy"

# --- 6. Wöchentliches Image-Update (So 04:17) -------------------------------
cat > /etc/cron.d/audio-stack-update <<EOF
17 4 * * 0 root $REPO_DIR/scripts/update.sh >> /var/log/audio-stack-update.log 2>&1
EOF

log "fertig."
ip="$(hostname -I | awk '{print $1}')"
log "  Audiobookshelf:  https://${ABS_HOST:-abs}.$DOMAIN"
log "  Pinchflat:       https://${PINCHFLAT_HOST:-pinchflat}.$DOMAIN (nur aus ADMIN_NETS)"
if [[ "${ABS_BIND:-127.0.0.1}" != "127.0.0.1" ]]; then
  log "  ABS-API direkt:  http://$ip:${ABS_PORT:-13378}   (ABS_BIND=${ABS_BIND}, unverschlüsselt)"
fi
if [[ -f "$COMPOSE_DIR/docker-compose.override.yml" ]]; then
  log "  WARNUNG: docker-compose.override.yml aktiv - Pinchflat direkt offen: http://$ip:${PINCHFLAT_PORT:-8945}"
fi
log "                   User: $PINCHFLAT_USER, Passwort in $COMPOSE_DIR/.env"
log "  Zertifikat:      $(openssl x509 -noout -enddate -in "$cert_dir/fullchain.pem" | cut -d= -f2)"
