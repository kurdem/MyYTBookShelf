#!/usr/bin/env bash
# Legt auf einem Proxmox-VE-Host eine Debian-13-VM für den Audio-Stack an:
#   - System-Disk (Cloud-Image) + separate Daten-Disk für die Bibliothek
#   - Cloud-Init: SSH-Key, DHCP, Vendor-Data klont dieses Repo und startet bootstrap.sh
#
# Aufruf auf dem PVE-Host (als root), Werte per Umgebung überschreiben:
#   REPO_URL=https://github.com/kurdem/MyYTBookShelf.git SSH_KEY_FILE=/root/admin-keys.pub \
#   VMID=210 DATA_DISK_GB=300 ./create-vm.sh
set -euo pipefail

VMID="${VMID:-210}"
NAME="${NAME:-audio}"
STORAGE="${STORAGE:-local-lvm}"            # VM-Disks + Cloud-Init-Drive
SNIPPET_STORAGE="${SNIPPET_STORAGE:-local}" # braucht Content-Typ "snippets"
BRIDGE="${BRIDGE:-vmbr0}"
VLAN="${VLAN:-}"                            # optional, z. B. 20
# Netzwerk: DHCP (Standard) oder feste IP, z. B. IPCONFIG="ip=192.168.10.50/24,gw=192.168.10.1"
IPCONFIG="${IPCONFIG:-ip=dhcp}"
NAMESERVER="${NAMESERVER:-}"                # optional, z. B. "192.168.10.1" (mehrere: Leerzeichen)
SEARCHDOMAIN="${SEARCHDOMAIN:-}"            # optional, z. B. home.example.de
MEMORY="${MEMORY:-2048}"
CORES="${CORES:-2}"
SYS_DISK="${SYS_DISK:-16G}"
DATA_DISK_GB="${DATA_DISK_GB:-200}"         # Größe = harte Obergrenze der Bibliothek
DATA_BACKUP="${DATA_BACKUP:-1}"             # 0 = Bibliothek aus vzdump-Backups ausnehmen
CIUSER="${CIUSER:-admin}"
# Public Key(s) des Rechners, von dem aus du dich anmeldest (nicht der Key des PVE-Hosts),
# eine Zeile pro Key. SSH-Login per Passwort ist im Debian-Cloud-Image deaktiviert.
SSH_KEY_FILE="${SSH_KEY_FILE:?SSH_KEY_FILE (Public Key) angeben}"
CIPASSWORD="${CIPASSWORD:-}"                # optional: Passwort für die Konsole (qm terminal / noVNC)
REPO_URL="${REPO_URL:?REPO_URL angeben}"
REPO_BRANCH="${REPO_BRANCH:-main}"
# Stack-Konfiguration für die erste .env (leer = Wert aus .env.example)
DOMAIN="${DOMAIN:-}"                        # z. B. home.example.de -> abs.home.example.de
ADMIN_NETS="${ADMIN_NETS:-}"                # z. B. "192.168.10.0/24 100.64.0.0/10"
LIBRARY_USERS="${LIBRARY_USERS:-}"          # z. B. alice,bob,shared
IMAGE_URL="${IMAGE_URL:-https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2}"
IMAGE_FILE="/var/lib/vz/template/cache/$(basename "$IMAGE_URL")"

die() { echo "FEHLER: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "als root auf dem PVE-Host ausführen"
[[ "$IPCONFIG" == ip=dhcp* || "$IPCONFIG" == *gw=* ]] || die "IPCONFIG mit fester IP braucht ein Gateway: ip=<ip>/<prefix>,gw=<gateway>"
[[ "$IPCONFIG" == ip=dhcp* || -n "$NAMESERVER" ]] || die "bei fester IP auch NAMESERVER angeben"
command -v qm >/dev/null || die "qm nicht gefunden - ist das ein Proxmox-VE-Host?"
qm status "$VMID" >/dev/null 2>&1 && die "VMID $VMID existiert bereits"
[[ -f "$SSH_KEY_FILE" ]] || die "SSH-Key $SSH_KEY_FILE nicht gefunden"
pvesm status --content snippets 2>/dev/null | awk 'NR>1{print $1}' | grep -x "$SNIPPET_STORAGE" >/dev/null \
  || die "Storage '$SNIPPET_STORAGE' hat keinen Content-Typ 'snippets' (Datacenter -> Storage -> Edit -> Content)"

# --- Cloud-Image holen --------------------------------------------------------
mkdir -p "$(dirname "$IMAGE_FILE")"
if [[ ! -f "$IMAGE_FILE" ]]; then
  echo "lade $IMAGE_URL"
  curl -fL --progress-bar -o "$IMAGE_FILE.part" "$IMAGE_URL"
  mv "$IMAGE_FILE.part" "$IMAGE_FILE"
fi

# --- Vendor-Data-Snippet (ergänzt das von PVE erzeugte User-Data) ------------
SNIPPET="${NAME}-vendor.yaml"
SNIPPET_PATH="$(pvesm path "${SNIPPET_STORAGE}:snippets/${SNIPPET}")"
mkdir -p "$(dirname "$SNIPPET_PATH")"
# Seed für die erste .env (nur gesetzte Werte); bootstrap.sh übernimmt sie beim Anlegen der .env
seed=""
for var in DOMAIN ADMIN_NETS LIBRARY_USERS; do
  [[ -n "${!var}" ]] && seed+="      ${var}=\"${!var}\""$'\n'
done
write_files=""
if [[ -n "$seed" ]]; then
  write_files="write_files:
  - path: /etc/audio-stack.env
    permissions: '0600'
    content: |
${seed}"
fi

cat > "$SNIPPET_PATH" <<EOF
#cloud-config
${write_files}package_update: true
packages:
  - git
  - qemu-guest-agent
  - ca-certificates
  - curl
runcmd:
  - systemctl enable --now qemu-guest-agent
  - [ sh, -c, "[ -d /opt/audio-stack ] || git clone --branch ${REPO_BRANCH} ${REPO_URL} /opt/audio-stack" ]
  - [ sh, -c, "/opt/audio-stack/scripts/bootstrap.sh > /var/log/audio-stack-bootstrap.log 2>&1" ]
EOF
echo "Snippet: $SNIPPET_PATH"

# --- VM anlegen ---------------------------------------------------------------
net0="virtio,bridge=${BRIDGE}"
[[ -n "$VLAN" ]] && net0="${net0},tag=${VLAN}"

qm create "$VMID" --name "$NAME" --memory "$MEMORY" --cores "$CORES" --cpu host \
  --ostype l26 --machine q35 --scsihw virtio-scsi-single --net0 "$net0" \
  --agent enabled=1 --serial0 socket --vga std --onboot 1

qm set "$VMID" --scsi0 "${STORAGE}:0,import-from=${IMAGE_FILE},discard=on,ssd=1,iothread=1"
qm resize "$VMID" scsi0 "$SYS_DISK"
qm set "$VMID" --scsi1 "${STORAGE}:${DATA_DISK_GB},discard=on,ssd=1,iothread=1,backup=${DATA_BACKUP}"
qm set "$VMID" --ide2 "${STORAGE}:cloudinit" --boot order=scsi0
qm set "$VMID" --ciuser "$CIUSER" --sshkeys "$SSH_KEY_FILE" --ipconfig0 "$IPCONFIG" \
  --cicustom "vendor=${SNIPPET_STORAGE}:snippets/${SNIPPET}"
[[ -n "$NAMESERVER" ]]   && qm set "$VMID" --nameserver "$NAMESERVER"
[[ -n "$SEARCHDOMAIN" ]] && qm set "$VMID" --searchdomain "$SEARCHDOMAIN"

[[ -n "$CIPASSWORD" ]] && qm set "$VMID" --cipassword "$CIPASSWORD"

qm start "$VMID"
echo
echo "VM $VMID gestartet. Bootstrap läuft im Gast, Log: /var/log/audio-stack-bootstrap.log"
if [[ "$IPCONFIG" == ip=dhcp* ]]; then
  echo "IP ermitteln (sobald der Guest Agent läuft):  qm guest cmd $VMID network-get-interfaces"
else
  echo "Netzwerk: $IPCONFIG  DNS: $NAMESERVER ${SEARCHDOMAIN:+(Suchdomain $SEARCHDOMAIN)}"
fi
echo "Anmeldung:  ssh ${CIUSER}@<ip>   (nur mit dem Key aus $SSH_KEY_FILE)"
