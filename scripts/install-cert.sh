#!/usr/bin/env bash
# Installiert ein (Wildcard-)Zertifikat für Caddy und lädt es ohne Downtime neu.
# Erst prüfen, dann tauschen: bei einem Fehler bleibt das bisherige Zertifikat aktiv.
#
# Aufruf (als root):  ./scripts/install-cert.sh <fullchain.pem> <privkey.pem>
#   fullchain.pem  Zertifikat inkl. Zwischenzertifikat(en), PEM
#   privkey.pem    privater Schlüssel, PEM, unverschlüsselt
#
# Variablen (optional):
#   MIN_DAYS=7     Mindest-Restlaufzeit in Tagen
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_DIR="$REPO_DIR/compose"
MIN_DAYS="${MIN_DAYS:-7}"

log() { echo "[install-cert] $*"; }
die() { echo "[install-cert] FEHLER: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "bitte als root ausführen"
[[ $# -eq 2 ]] || die "Aufruf: $0 <fullchain.pem> <privkey.pem>"
src_cert="$1"; src_key="$2"
[[ -r "$src_cert" ]] || die "Zertifikat '$src_cert' nicht lesbar"
[[ -r "$src_key" ]]  || die "Schlüssel '$src_key' nicht lesbar"

set -a; . "$COMPOSE_DIR/.env"; set +a
: "${APP_ROOT:?}" "${DOMAIN:?}"
cert_dir="$APP_ROOT/caddy/certs"

# --- Prüfungen ----------------------------------------------------------------
openssl x509 -in "$src_cert" -noout 2>/dev/null || die "'$src_cert' ist kein PEM-Zertifikat"
openssl pkey -in "$src_key" -noout -passin pass: 2>/dev/null \
  || die "'$src_key' ist kein lesbarer, unverschlüsselter PEM-Schlüssel"

cert_pub="$(openssl x509 -in "$src_cert" -noout -pubkey | openssl sha256)"
key_pub="$(openssl pkey -in "$src_key" -pubout | openssl sha256)"
[[ "$cert_pub" == "$key_pub" ]] || die "Schlüssel passt nicht zum Zertifikat"

san="$(openssl x509 -in "$src_cert" -noout -ext subjectAltName 2>/dev/null | tail -n +2 | tr -d ' ')"
for host in "${ABS_HOST:-abs}.$DOMAIN" "${PINCHFLAT_HOST:-pinchflat}.$DOMAIN"; do
  if [[ ",$san," != *",DNS:*.$DOMAIN,"* && ",$san," != *",DNS:$host,"* ]]; then
    die "Zertifikat deckt $host nicht ab (SAN: ${san:-leer})"
  fi
done

openssl x509 -in "$src_cert" -noout -checkend 0 >/dev/null || die "Zertifikat ist abgelaufen"
openssl x509 -in "$src_cert" -noout -checkend $((MIN_DAYS * 86400)) >/dev/null \
  || die "Zertifikat läuft in weniger als $MIN_DAYS Tagen ab (MIN_DAYS=0 zum Übergehen)"

if [[ "$(grep -c 'BEGIN CERTIFICATE' "$src_cert")" -lt 2 ]]; then
  log "HINWEIS: nur ein Zertifikat in '$src_cert' - fehlt das Zwischenzertifikat? iOS lehnt unvollständige Ketten ggf. ab"
fi

not_after="$(openssl x509 -in "$src_cert" -noout -enddate | cut -d= -f2)"
subject="$(openssl x509 -in "$src_cert" -noout -subject | sed 's/^subject=//')"
issuer="$(openssl x509 -in "$src_cert" -noout -issuer | sed 's/^issuer=//')"

# --- Installation (atomar, mit Backup) ---------------------------------------
mkdir -p "$cert_dir"; chmod 700 "$cert_dir"
ts="$(date +%Y%m%d-%H%M%S)"
for f in fullchain.pem privkey.pem; do
  [[ -f "$cert_dir/$f" ]] && cp -p "$cert_dir/$f" "$cert_dir/$f.bak-$ts"
done
install -m 644 "$src_cert" "$cert_dir/.fullchain.pem.new"
install -m 600 "$src_key"  "$cert_dir/.privkey.pem.new"
mv -f "$cert_dir/.fullchain.pem.new" "$cert_dir/fullchain.pem"
mv -f "$cert_dir/.privkey.pem.new"  "$cert_dir/privkey.pem"
# alte Backups aufräumen: die letzten 3 Stände behalten
for f in fullchain.pem privkey.pem; do
  find "$cert_dir" -maxdepth 1 -name "$f.bak-*" -printf '%f\n' | sort -r | tail -n +4 \
    | while read -r old; do rm -f "$cert_dir/$old"; done
done
# Ablaufdatum maschinenlesbar ablegen (z. B. für Home Assistant)
date -u -d "$not_after" +%Y-%m-%dT%H:%M:%SZ > "$cert_dir/notafter.txt"

# --- Caddy neu laden ----------------------------------------------------------
# --force ist nötig: Caddy erkennt geänderte Zertifikatsdateien bei unveränderter Konfiguration nicht
if [[ -n "$(docker ps -q --filter 'name=^caddy$')" ]]; then
  docker exec caddy caddy reload --config /etc/caddy/Caddyfile --force
  log "Caddy neu geladen"
else
  docker compose --project-directory "$COMPOSE_DIR" up -d caddy
  log "Caddy gestartet"
fi

log "installiert: $subject"
log "  Aussteller: $issuer"
log "  gültig bis: $not_after"
