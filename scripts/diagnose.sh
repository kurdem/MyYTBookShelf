#!/usr/bin/env bash
# Sammelt alle für die Fehlersuche relevanten Informationen in einem Lauf.
# Ändert nichts am System. Passwörter werden ausgeblendet.
#
# Aufruf (als root):  ./scripts/diagnose.sh [client-ip] | tee /tmp/diagnose.txt
#   client-ip  optional: IP eines Geräts, das Probleme hat (z. B. iPad) -> Ping-/MTU-Test
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_DIR="$REPO_DIR/compose"
CLIENT_IP="${1:-}"

sec()  { printf '\n===== %s =====\n' "$*"; }
ok()   { printf '  [OK]   %s\n' "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; WARNINGS+=("$*"); }
info() { printf '         %s\n' "$*"; }
WARNINGS=()

[[ $EUID -eq 0 ]] || { echo "bitte als root ausführen (sudo)"; exit 1; }
if [[ -f "$COMPOSE_DIR/.env" ]]; then set -a; . "$COMPOSE_DIR/.env"; set +a; fi
ABS_HOST="${ABS_HOST:-abs}"; PINCHFLAT_HOST="${PINCHFLAT_HOST:-pinchflat}"
ABS_FQDN="$ABS_HOST.${DOMAIN:-example.com}"; PF_FQDN="$PINCHFLAT_HOST.${DOMAIN:-example.com}"
CERT="${APP_ROOT:-/srv/audio/app}/caddy/certs/fullchain.pem"
KEY="${APP_ROOT:-/srv/audio/app}/caddy/certs/privkey.pem"

# ------------------------------------------------------------------------------
sec "System"
info "Host: $(hostname)   Zeit: $(date -Is)"
ip -br addr | grep -v '^lo' | sed 's/^/         /'
ip -br link | grep -v '^lo' | awk '{print "         MTU " $1 ": " $0}' | sed 's/<.*mtu/mtu/' | cut -c1-90
info "Default-Route: $(ip route show default | head -1)"
info "DNS: $(grep -E '^(nameserver|search)' /etc/resolv.conf | tr '\n' ' ')"

sec "Repo und Konfiguration"
info "Commit: $(git -C "$REPO_DIR" log --oneline -1 2>/dev/null)"
changes="$(git -C "$REPO_DIR" status --short 2>/dev/null)"
if [[ -n "$changes" ]]; then
  warn "lokale Änderungen im Repo (blockieren git pull):"; echo "$changes" | sed 's/^/           /'
else ok "keine lokalen Änderungen"; fi
info ".env (ohne Passwörter):"
grep -vE '^\s*#|^\s*$|PASSWORD' "$COMPOSE_DIR/.env" 2>/dev/null | sed 's/^/           /'
info "Hostnamen: Audiobookshelf=$ABS_FQDN  Pinchflat=$PF_FQDN"

# ------------------------------------------------------------------------------
sec "Container"
docker ps -a --format '{{.Names}}\t{{.Status}}\t{{.Ports}}' | sed 's/^/         /'
for c in caddy audiobookshelf pinchflat; do
  if [[ -n "$(docker ps -q --filter "name=^${c}$" --filter status=running)" ]]; then ok "$c läuft"
  else warn "$c läuft nicht"; fi
done
abs_status="$(docker exec caddy wget -qO- -T 5 http://audiobookshelf:80/status 2>/dev/null)"
if [[ -n "$abs_status" ]]; then ok "Caddy erreicht Audiobookshelf intern: $abs_status"
else warn "Caddy erreicht audiobookshelf:80 intern nicht"; fi

sec "Caddy-Konfiguration"
if diff -q <(docker exec caddy cat /etc/caddy/Caddyfile 2>/dev/null) "$COMPOSE_DIR/caddy/Caddyfile" >/dev/null; then
  ok "Caddyfile im Container = Caddyfile auf der Platte"
else
  warn "Caddyfile im Container weicht von der Datei ab (alter Stand im Container?)"
  diff <(docker exec caddy cat /etc/caddy/Caddyfile 2>/dev/null) "$COMPOSE_DIR/caddy/Caddyfile" | sed 's/^/           /'
fi
if docker exec caddy caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1; then ok "caddy validate"
else warn "caddy validate meldet Fehler:"; docker exec caddy caddy validate --config /etc/caddy/Caddyfile 2>&1 | tail -3 | sed 's/^/           /'; fi
info "Hosts in der aktiven Konfiguration: $(docker exec caddy caddy adapt --config /etc/caddy/Caddyfile 2>/dev/null | grep -oE '"host":\["[^]]*\]' | tr '\n' ' ')"

# ------------------------------------------------------------------------------
sec "Zertifikat (Datei)"
if [[ -s "$CERT" ]]; then
  info "Subject: $(openssl x509 -in "$CERT" -noout -subject | sed 's/^subject=//')"
  info "Issuer:  $(openssl x509 -in "$CERT" -noout -issuer | sed 's/^issuer=//')"
  nb="$(openssl x509 -in "$CERT" -noout -startdate | cut -d= -f2)"; na="$(openssl x509 -in "$CERT" -noout -enddate | cut -d= -f2)"
  info "Gültig:  $nb  bis  $na"
  san="$(openssl x509 -in "$CERT" -noout -ext subjectAltName 2>/dev/null | tail -n +2 | tr -d ' ')"
  info "SAN:     ${san:-<keiner>}"
  if [[ "$(openssl x509 -in "$CERT" -noout -subject | sed 's/^subject=//')" == "$(openssl x509 -in "$CERT" -noout -issuer | sed 's/^issuer=//')" ]]; then
    warn "selbstsigniert (Platzhalter aus bootstrap.sh?) - iOS vertraut dem nicht"
  fi
  n="$(grep -c 'BEGIN CERTIFICATE' "$CERT")"
  if (( n >= 2 )); then ok "Kette enthält $n Zertifikate"; else warn "nur 1 Zertifikat in fullchain.pem - Zwischenzertifikat fehlt"; fi
  if [[ "$(openssl x509 -in "$CERT" -noout -pubkey | openssl sha256)" == "$(openssl pkey -in "$KEY" -pubout 2>/dev/null | openssl sha256)" ]]; then
    ok "Schlüssel passt zum Zertifikat"; else warn "Schlüssel passt NICHT zum Zertifikat"; fi
  # Apple-Vorgaben für TLS-Serverzertifikate (iOS 13+/macOS 10.15+)
  days=$(( ( $(date -d "$na" +%s) - $(date -d "$nb" +%s) ) / 86400 ))
  if (( days > 825 )); then warn "Laufzeit $days Tage > 825: iOS/macOS lehnen das Zertifikat ab"
  elif (( days > 398 )); then info "Laufzeit $days Tage (> 398: nur für eigene/private CA zulässig, nicht für öffentliche CAs)"
  else ok "Laufzeit $days Tage"; fi
  eku="$(openssl x509 -in "$CERT" -noout -ext extendedKeyUsage 2>/dev/null | tail -n +2)"
  if [[ "$eku" == *"TLS Web Server Authentication"* ]]; then ok "EKU serverAuth vorhanden"
  else warn "EKU serverAuth fehlt (${eku:-keine EKU}) - von Apple verlangt"; fi
  sig="$(openssl x509 -in "$CERT" -noout -text | awk -F': ' '/Signature Algorithm/{print $2; exit}')"
  [[ "$sig" == *sha1* || "$sig" == *md5* ]] && warn "Signatur $sig - Apple verlangt SHA-2" || ok "Signatur $sig"
  bits="$(openssl x509 -in "$CERT" -noout -text | grep -oE 'Public-Key: \([0-9]+ bit' | grep -oE '[0-9]+')"
  info "Schlüssellänge: ${bits:-?} Bit"
  for h in "$ABS_FQDN" "$PF_FQDN"; do
    [[ ",$san," == *",DNS:*.${DOMAIN:-x},"* || ",$san," == *",DNS:$h,"* ]] && ok "SAN deckt $h ab" || warn "SAN deckt $h NICHT ab"
  done
else
  warn "kein Zertifikat unter $CERT"
fi

sec "Zertifikat (was Caddy ausliefert)"
served="$(openssl s_client -connect 127.0.0.1:443 -servername "$ABS_FQDN" -showcerts </dev/null 2>/dev/null)"
if [[ -n "$served" ]]; then
  info "ausgeliefert: $(echo "$served" | openssl x509 -noout -subject -enddate 2>/dev/null | tr '\n' ' ')"
  info "Zertifikate in der ausgelieferten Kette: $(echo "$served" | grep -c 'BEGIN CERTIFICATE')"
  info "Prüfung gegen die CAs dieser VM: $(echo "$served" | grep -m1 'Verify return code')"
  info "(\"unable to get local issuer\" ist normal, wenn die eigene Root-CA auf der VM nicht installiert ist)"
else
  warn "kein TLS-Handshake auf 127.0.0.1:443 für $ABS_FQDN"
fi

# ------------------------------------------------------------------------------
sec "HTTP-Tests"
t() { # name url [extra curl args]
  local name="$1" url="$2"; shift 2
  local out; out="$(curl -sk -o /dev/null -m 20 -w '%{http_code} %{http_version} %{size_download}B %{time_total}s' "$@" "$url" 2>&1)"
  info "$(printf '%-34s %s' "$name" "$out")"
}
t "Caddy  https://$ABS_FQDN/"            "https://$ABS_FQDN/"            --resolve "$ABS_FQDN:443:127.0.0.1"
t "Caddy  https://$ABS_FQDN/status"      "https://$ABS_FQDN/status"      --resolve "$ABS_FQDN:443:127.0.0.1"
t "Caddy  http://$ABS_FQDN/ (Redirect)"  "http://$ABS_FQDN/"             --resolve "$ABS_FQDN:80:127.0.0.1"
abs_pub="$(docker port audiobookshelf 80 2>/dev/null | tr '\n' ' ')"
if [[ -n "$abs_pub" ]]; then
  info "ABS direkt veröffentlicht auf: $abs_pub"
  t "Direkt http://127.0.0.1:${ABS_PORT:-13378}/status" "http://127.0.0.1:${ABS_PORT:-13378}/status"
fi
if [[ -n "$(docker port pinchflat 8945 2>/dev/null)" ]]; then
  info "Pinchflat direkt veröffentlicht (docker-compose.override.yml):"
  t "Direkt http://127.0.0.1:${PINCHFLAT_PORT:-8945}/" "http://127.0.0.1:${PINCHFLAT_PORT:-8945}/"
else
  ok "Pinchflat nur über Caddy erreichbar"
fi
alt="$(curl -skI -m 10 --resolve "$ABS_FQDN:443:127.0.0.1" "https://$ABS_FQDN/" | grep -i '^alt-svc')"
[[ -n "$alt" ]] && warn "Caddy kündigt HTTP/3 an ($alt), Port 443/udp ist aber nicht freigegeben" || ok "kein HTTP/3-Alt-Svc"
info "Namensauflösung in der VM: $ABS_FQDN -> $(getent hosts "$ABS_FQDN" | awk '{print $1}' | tr '\n' ' ')"

# ------------------------------------------------------------------------------
sec "Bibliothek"
LIB="${LIBRARY_ROOT:-/srv/audio/library}/youtube"
info "Dateitypen:"; find "$LIB" -type f | sed 's/.*\.//' | sort | uniq -c | sed 's/^/           /'
bad="$(find "$LIB" -mindepth 1 -maxdepth 1 -type d | grep -E '[#%?]| $|\.$')"
[[ -n "$bad" ]] && { warn "Benutzerordner mit Sonderzeichen (#, %, ?, Leerzeichen/Punkt am Ende):"; echo "$bad" | sed 's/^/           /'; } || ok "Benutzerordner ohne problematische Zeichen"
wrong="$(find "$LIB" ! -user "${PUID:-1000}" | head -5)"
[[ -n "$wrong" ]] && { warn "Dateien nicht im Besitz von UID ${PUID:-1000} (Auszug):"; echo "$wrong" | sed 's/^/           /'; } || ok "Besitzer UID ${PUID:-1000}"
info "Codecs (max. 5 Dateien):"
docker exec audiobookshelf sh -c 'find /audiobooks/youtube -type f \( -name "*.m4a" -o -name "*.m4b" -o -name "*.mp3" -o -name "*.webm" -o -name "*.opus" \) | head -5 | while read -r f; do printf "           %s: " "$(basename "$f")"; ffprobe -v error -show_entries stream=codec_type,codec_name -of csv=p=0 "$f" | tr "\n" " "; echo; done' 2>/dev/null

# ------------------------------------------------------------------------------
sec "Fehler in den Logs (letzte 24 h)"
for c in caddy audiobookshelf; do
  info "$c:"; docker logs --since 24h "$c" 2>&1 | grep -iE 'error|warn|fail|denied|EACCES' | tail -10 | cut -c1-220 | sed 's/^/           /'
done

# ------------------------------------------------------------------------------
if [[ -n "$CLIENT_IP" ]]; then
  sec "Netz zum Client $CLIENT_IP"
  info "Route: $(ip route get "$CLIENT_IP" 2>/dev/null | head -1)"
  for size in 1472 1400 1300 1200; do
    if ping -c 2 -W 2 -M "do" -s "$size" "$CLIENT_IP" >/dev/null 2>&1; then ok "Ping $((size+28)) Byte ohne Fragmentierung"
    else warn "Ping $((size+28)) Byte ohne Fragmentierung fehlgeschlagen"; fi
  done
  info "(alle fehlgeschlagen = Client antwortet nicht auf Ping; nur die großen = MTU-Problem auf dem Weg)"
fi

# ------------------------------------------------------------------------------
sec "Zusammenfassung"
if (( ${#WARNINGS[@]} == 0 )); then ok "keine Auffälligkeiten"
else for w in "${WARNINGS[@]}"; do printf '  [WARN] %s\n' "$w"; done; fi
