# Netzwerk: feste IP und DNS

Stand: 2026-11-30.

Die VM bekommt ihre Netzwerkkonfiguration über **Cloud-Init von Proxmox**. Feste IP, DNS-Server und Suchdomain setzt du deshalb auf dem PVE-Host,
nicht in der VM. Für die Hostnamen `abs.<DOMAIN>` und `pinchflat.<DOMAIN>` brauchst du zusätzlich DNS-Einträge auf deinem DNS-Server.

## 1. Bei neuer VM: direkt beim Anlegen

```bash
REPO_URL=https://github.com/kurdem/MyYTBookShelf.git \
SSH_KEY_FILE=/root/admin-keys.pub \
VMID=210 DATA_DISK_GB=300 \
IPCONFIG="ip=192.168.10.50/24,gw=192.168.10.1" \
NAMESERVER="192.168.10.1" \
SEARCHDOMAIN="home.example.de" \
DOMAIN="home.example.de" \
ADMIN_NETS="192.168.10.0/24 100.64.0.0/10" \
LIBRARY_USERS="alice,bob,shared" \
./create-vm.sh
```

| Variable | Bedeutung |
|---|---|
| `IPCONFIG` | `ip=<IP>/<Präfix>,gw=<Gateway>`. Ohne Angabe gilt `ip=dhcp` |
| `NAMESERVER` | DNS-Server, mehrere mit Leerzeichen getrennt. Pflicht bei fester IP |
| `SEARCHDOMAIN` | optional, Suchdomain für kurze Namen |
| `DOMAIN`, `ADMIN_NETS`, `LIBRARY_USERS` | werden in die erste `compose/.env` übernommen |

Das Skript bricht ab, wenn bei fester IP das Gateway oder `NAMESERVER` fehlt.

## 2. Bei bestehender VM umstellen

Auf dem PVE-Host:

```bash
qm set <vmid> --ipconfig0 ip=192.168.10.50/24,gw=192.168.10.1
qm set <vmid> --nameserver "192.168.10.1" --searchdomain home.example.de
qm cloudinit dump <vmid> network        # Kontrolle: was bekommt die VM?
qm reboot <vmid>
```

Proxmox schreibt das Cloud-Init-Laufwerk beim Start neu. Weil sich die Konfiguration ändert, ändert sich auch die Instance-ID, und cloud-init wendet Netzwerk und Keys neu an *(ungeprüft)*.
Dabei läuft `bootstrap.sh` erneut. Das ist unkritisch, das Skript ist idempotent und lässt eine bestehende `.env` unverändert.

**Nicht in der VM von Hand ändern:** Die Netzwerkdateien in der VM erzeugt cloud-init. Manuelle Änderungen können beim nächsten Lauf überschrieben werden.
Willst du das Netzwerk trotzdem in der VM selbst verwalten, schaltest du die Netzwerkkonfiguration von cloud-init ab:

```bash
echo 'network: {config: disabled}' | sudo tee /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
```

## 3. Alternative: DHCP-Reservierung

Eine feste Zuordnung von MAC-Adresse zu IP im Router oder DHCP-Server ist am einfachsten und braucht keine Änderung an der VM.
Die MAC steht in Proxmox unter *VM → Hardware → Network Device* oder in `qm config <vmid> | grep net0`.
DNS-Server und Suchdomain kommen dann ebenfalls per DHCP.

## 4. DNS-Einträge für den Stack

Auf deinem DNS-Server, z. B. AD-DNS, Pi-hole oder Router:

| Name | Typ | Ziel |
|---|---|---|
| `audio.<DOMAIN>` (optional) | A | `192.168.10.50` |
| `abs.<DOMAIN>` | A oder CNAME → `audio.<DOMAIN>` | VM |
| `pinchflat.<DOMAIN>` | A oder CNAME → `audio.<DOMAIN>` | VM |

- **Der interne DNS muss die Zone vollständig selbst beantworten,** auch AAAA mit „kein Eintrag“. Leitet er AAAA-Anfragen nach außen weiter
  und gibt es dort z. B. einen Wildcard-CNAME, verbinden sich iOS-Geräte teilweise zum falschen Ziel.
  Prüfen: `dig +short AAAA <name> @<interner-dns>` muss leer sein. Siehe [troubleshooting-reverse-proxy.md](troubleshooting-reverse-proxy.md).
- Die Namen müssen zum Wildcard-Zertifikat `*.<DOMAIN>` passen, siehe [reverse-proxy-caddy.md](reverse-proxy-caddy.md).
- Von außen per VPN (z. B. NetBird): Die Clients müssen denselben internen DNS nutzen oder einen eigenen Eintrag haben, der auf die VM zeigt.
  Gibt es einen öffentlichen DNS-Eintrag mit anderem Ziel, brauchst du Split-DNS.

## 5. Prüfen

In der VM:

```bash
ip -br addr                     # feste IP auf dem Interface?
ip route                        # default via <Gateway>?
cat /etc/resolv.conf            # DNS-Server und search
resolvectl status 2>/dev/null   # falls systemd-resolved aktiv ist
getent hosts abs.<DOMAIN>       # Namensauflösung aus der VM
```

Vom Admin-Rechner:

```bash
nslookup abs.<DOMAIN>
curl -I https://abs.<DOMAIN>
```

Unter Windows: `Resolve-DnsName abs.<DOMAIN>`.

## Quellen

- [Proxmox VE – Cloud-Init Support](https://pve.proxmox.com/wiki/Cloud-Init_Support)
- [Proxmox VE – `qm` Manpage (`ipconfig`, `nameserver`, `searchdomain`)](https://pve.proxmox.com/pve-docs/qm.1.html)
- [cloud-init – Network configuration (deaktivieren)](https://cloudinit.readthedocs.io/en/latest/reference/network-config.html)
