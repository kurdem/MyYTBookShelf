# Reverse Proxy: Zoraxy vor Audiobookshelf und Pinchflat

Stand: 2026-11-28. **Status: ungetestet, Prüfung steht aus.**

> **Alternative zum Standard.** Der Stack bringt Caddy als Reverse Proxy mit ([reverse-proxy-caddy.md](reverse-proxy-caddy.md)).
> Für Zoraxy entfernst du den Service `caddy` aus `compose/docker-compose.yml` setzt `ABS_BIND=0.0.0.0` in `compose/.env` und schaltest Pinchflat über `compose/direct-ports.yml` frei (als `compose/docker-compose.override.yml`). Bezieht sich auf Zoraxy v3, die Bezeichnungen in der Oberfläche können je nach Version leicht abweichen.

## Voraussetzungen

- DNS-Einträge `abs.<domain>` und `pinchflat.<domain>` zeigen auf die IP von Zoraxy: öffentlich als A-Record, für den rein internen Betrieb im internen DNS.
- Zoraxy lauscht auf Port 443 und für die HTTP-Challenge von ACME auch auf Port 80.

## 1. Zertifikat

*TLS/SSL Certificates → ACME Tool*

- E-Mail-Adresse eintragen, als CA Let's Encrypt wählen, beide Hostnamen eintragen, Auto-Renew aktivieren.
- Ist der Server nur intern erreichbar, funktioniert die HTTP-Prüfung nicht. Dann die **DNS-Challenge** nutzen, die Zoraxy für mehrere DNS-Anbieter unterstützt.
- Ein Zertifikat muss keinem Host zugeordnet werden. Zoraxy v3 sucht das passende Zertifikat automatisch.

Ein öffentlich vertrauenswürdiges Zertifikat erspart auf iOS das Vertrauen-Setzen für die eigene CA, siehe [troubleshooting-reverse-proxy.md](troubleshooting-reverse-proxy.md).

## 2. Proxy-Regeln

*HTTP Proxy → Create Proxy Rules*, je eine Regel:

| Feld | Audiobookshelf | Pinchflat |
|---|---|---|
| Proxy Type | Host | Host |
| Matching Keyword / Domain | `abs.<domain>` | `pinchflat.<domain>` |
| Target IP / Domain | `<VM-IP>:13378` | `<VM-IP>:8945` |
| Target uses TLS | aus | aus |

## 3. WebSocket

Hier ist nichts zu tun. Zoraxy erkennt WebSocket-Verbindungen automatisch an den Headern und leitet sie selbst weiter. ABS braucht diese Verbindung zwingend.

## 4. Zugriffsschutz

- **Audiobookshelf:** In Zoraxy **keine** Basic Auth und kein SSO setzen. ABS meldet die App selbst per Token an, eine vorgeschaltete Anmeldung bricht die iOS-App.
- **Pinchflat:** Hat eine eigene Basic Auth aus `compose/.env`. Pinchflat muss nicht von außen erreichbar sein. Deshalb in Zoraxy eine Access Rule (Whitelist mit LAN- und VPN-Netzen) an die Proxy-Regel hängen.

## 5. Weiterleitung auf HTTPS

In den Zoraxy-Einstellungen die Weiterleitung von HTTP auf HTTPS aktivieren. In der App trotzdem gleich `https://…` eintragen, damit keine Weiterleitung nötig ist.

## 6. Direktzugriff einschränken (optional)

In der VM die Ports 13378 und 8945 per Firewall für alle Absender außer der Zoraxy-IP sperren. Sonst lässt sich der Proxy umgehen.

## 7. Test

```bash
curl -I https://abs.<domain>                 # 200, gültiges Zertifikat
curl -s https://abs.<domain>/ping            # (ungeprüft) liefert {"success":true}
```

Danach in der ABS-App `https://abs.<domain>` eintragen und ein Cover sowie die Wiedergabe prüfen.
Klappt es nicht, stehen die Prüfschritte in [troubleshooting-reverse-proxy.md](troubleshooting-reverse-proxy.md).

## Quellen

- [Zoraxy – README](https://github.com/tobychui/zoraxy)
- [Zoraxy Wiki – Getting Started](https://github.com/tobychui/zoraxy/wiki/Getting-Started)
- [Zoraxy v3 – Zertifikate und Access Filter](https://dev.to/tobychui/zoraxy-v3-the-brand-new-reverse-proxy-server-for-noobs-f57)
- [Audiobookshelf – README, Reverse Proxy](https://github.com/advplyr/audiobookshelf)
