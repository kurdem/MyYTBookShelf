# Reverse Proxy: Caddy mit manuellem Wildcard-Zertifikat

Stand: 2026-11-29. Teil des Stacks (`compose/docker-compose.yml`, Service `caddy`).
**Status:** Skripte geprüft (shellcheck, Funktionstest von `install-cert.sh` mit Test-Zertifikaten). Das Caddyfile wurde nicht mit `caddy validate` geprüft, ein Lauf auf der Ziel-VM steht aus.

## Aufbau

```
Client ──443──► caddy ──► audiobookshelf:80   (<ABS_HOST>.<DOMAIN>, für alle)
                     └──► pinchflat:8945      (<PINCHFLAT_HOST>.<DOMAIN>, nur ADMIN_NETS, sonst 403)
Client ──13378─────────► audiobookshelf:80   (direkt, HTTP, nur mit ABS_BIND=0.0.0.0, z. B. Home Assistant)
```

- Hostnamen per `compose/.env`: `ABS_HOST` (Standard `abs`), `PINCHFLAT_HOST` (Standard `pinchflat`). Das Caddyfile nicht editieren.
- Audiobookshelf hat zusätzlich einen direkten HTTP-Port (13378). Er ist standardmäßig nur lokal und mit `ABS_BIND=0.0.0.0` aus dem Netz erreichbar, z. B. für Home Assistant.
  Pinchflat direkt nur zur Fehlersuche per `compose/direct-ports.yml`, siehe README.
- Nur HTTP/1.1 und HTTP/2. HTTP/3 ist abgeschaltet, weil Port 443/udp nicht veröffentlicht ist.
- Zugriffslog für ABS ist an: `docker logs -f caddy`. Die Docker-Logs sind auf 3 × 10 MB je Container begrenzt.
- `compose/caddy/` ist als Ordner eingebunden. Änderungen am Caddyfile werden mit `docker exec caddy caddy reload --config /etc/caddy/Caddyfile` wirksam.
- Port 80 leitet auf HTTPS weiter.
- Kein ACME (`auto_https disable_certs`). Das Zertifikat kommt per Hand von deinem bestehenden Reverse Proxy.
- WebSocket für ABS leitet `reverse_proxy` ohne Zusatzkonfiguration durch.

| Datei | Zweck |
|---|---|
| `compose/caddy/Caddyfile` | Sites `{$ABS_HOST}.{$DOMAIN}` und `{$PINCHFLAT_HOST}.{$DOMAIN}` |
| `compose/.env` → `DOMAIN` | Basisdomain, z. B. `home.example.de` |
| `compose/.env` → `ADMIN_NETS` | CIDR-Liste mit Zugriff auf Pinchflat, in Anführungszeichen |
| `/srv/audio/app/caddy/certs/fullchain.pem` | Zertifikat inkl. Zwischenzertifikat |
| `/srv/audio/app/caddy/certs/privkey.pem` | privater Schlüssel (600, root, nicht im Git) |
| `/srv/audio/app/caddy/certs/notafter.txt` | Ablaufdatum (ISO 8601, UTC), z. B. für Home Assistant |

## Ersteinrichtung

1. `DOMAIN` und `ADMIN_NETS` beim Anlegen der VM an `create-vm.sh` übergeben (siehe README, Deployment).
   Bei bestehender VM stattdessen in `compose/.env` ändern und `bootstrap.sh` erneut ausführen.
2. DNS: `abs.<DOMAIN>` und `pinchflat.<DOMAIN>` zeigen auf die VM-IP, siehe [netzwerk-ip-dns.md](netzwerk-ip-dns.md).
3. Ohne Zertifikat legt `bootstrap.sh` ein selbstsigniertes Platzhalter-Zertifikat (30 Tage) an, damit Caddy startet.
4. Das echte Wildcard-Zertifikat installieren, siehe unten.

## Zertifikat installieren oder erneuern

```bash
# vom Admin-Rechner
scp fullchain.pem privkey.pem admin@<vm>:/tmp/
ssh admin@<vm> 'sudo /opt/audio-stack/scripts/install-cert.sh /tmp/fullchain.pem /tmp/privkey.pem && rm -f /tmp/fullchain.pem /tmp/privkey.pem'
```

`install-cert.sh` prüft **vor** dem Tausch. Bei einem Fehler bleibt das bisherige Zertifikat aktiv.

| Prüfung | Abbruch bei |
|---|---|
| Format | kein PEM-Zertifikat bzw. verschlüsselter oder ungültiger Schlüssel |
| Schlüsselpaar | Public Key von Zertifikat und Schlüssel verschieden |
| SAN | weder `*.<DOMAIN>` noch die beiden Hostnamen enthalten |
| Laufzeit | abgelaufen oder weniger als `MIN_DAYS` (Standard 7) Tage gültig |
| Kette | nur Hinweis, wenn kein Zwischenzertifikat enthalten ist |

Danach:
- Dateien atomar ersetzen, die letzten drei Stände bleiben als `*.bak-<Zeitstempel>` erhalten.
- `notafter.txt` schreiben.
- Caddy neu laden: `docker exec caddy caddy reload --config /etc/caddy/Caddyfile --force`.
  `--force` ist nötig, weil Caddy geänderte Zertifikatsdateien bei unveränderter Konfiguration nicht erkennt.

**Zertifikatsformat vom Quell-Proxy:**
- Caddy braucht `fullchain.pem` (Server- und Zwischenzertifikat) und den unverschlüsselten Schlüssel als PEM.
- Bei einem Export als PFX/PKCS#12:
  ```bash
  openssl pkcs12 -in wildcard.pfx -nokeys -out fullchain.pem
  openssl pkcs12 -in wildcard.pfx -nocerts -nodes -out privkey.pem
  ```
- Ein Zertifikat der eigenen internen CA funktioniert ebenfalls. Auf iOS muss die Root-CA dann als vertrauenswürdig markiert sein (siehe [troubleshooting-reverse-proxy.md](troubleshooting-reverse-proxy.md), Schritt 3).

**Wichtig:** Caddy erneuert ein so eingebundenes Zertifikat nicht selbst. Läuft es ab, scheitern die Apps am TLS-Handshake.
Das Ablaufdatum steht in `notafter.txt` und wird bei jedem `bootstrap.sh`-Lauf ausgegeben.

## Pinchflat-Zugriff (`ADMIN_NETS`)

- Anfragen von außerhalb der Netze in `ADMIN_NETS` beantwortet Caddy mit 403. ABS bleibt für alle erreichbar.
- Standard: private RFC-1918-Netze plus `100.64.0.0/10` (CGNAT, u. a. NetBird/Tailscale).
- *(ungeprüft)* Caddy sieht die echte Client-IP nur, wenn Docker die Quelladresse beim Port-Publishing erhält. Das ist bei IPv4 über iptables der Normalfall. Falls Pinchflat trotz Admin-Netz 403 liefert, im Caddy-Log `remote_ip` prüfen: `docker logs caddy`.

## Test

```bash
curl -I https://abs.<DOMAIN>                                   # 200 bzw. 302, gültiges Zertifikat
curl -sI https://pinchflat.<DOMAIN> | head -1                  # aus ADMIN_NETS: 401 (Pinchflat Basic Auth)
openssl s_client -connect abs.<DOMAIN>:443 -servername abs.<DOMAIN> </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -enddate                       # richtiges Zertifikat ausgeliefert?
```

Danach in der ABS-App `https://abs.<DOMAIN>` eintragen und ein Cover sowie die Wiedergabe prüfen.

## Alternative: externer Reverse Proxy (Zoraxy)

Soll stattdessen ein vorhandener Proxy wie Zoraxy vorne stehen (siehe [reverse-proxy-zoraxy.md](reverse-proxy-zoraxy.md)), entfernst du den Service `caddy` aus der Compose-Datei setzt `ABS_BIND=0.0.0.0` in `compose/.env` und schaltest Pinchflat über `compose/direct-ports.yml` dauerhaft frei.

## Quellen

- [Caddy – tls-Direktive](https://caddyserver.com/docs/caddyfile/directives/tls)
- [Caddy – reload `--force`](https://manpages.ubuntu.com/manpages/resolute/man8/caddy-reload.8.html)
- [Caddy Community – Neustart nach eigenem Zertifikat](https://caddy.community/t/does-caddy-need-to-be-restarted-after-renewing-my-own-certificate/25969)
- [Caddy – Globale Optionen (`auto_https`)](https://caddyserver.com/docs/caddyfile/options#auto-https)
- [Caddy – `remote_ip`-Matcher](https://caddyserver.com/docs/caddyfile/matchers#remote-ip)
