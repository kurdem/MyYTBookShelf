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
IMAGE_URL="${IMAGE_URL:-https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2}"
IMAGE_FILE="/var/lib/vz/template/cache/$(basename "$IMAGE_URL")"

die() { echo "FEHLER: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "als root auf dem PVE-Host ausführen"
command -v qm >/dev/null || die "qm nicht gefunden - ist das ein Proxmox-VE-Host?"
qm status "$VMID" >/dev/null 2>&1 && die "VMID $VMID existiert bereits"
[[ -f "$SSH_KEY_FILE" ]] || die "SSH-Key $SSH_KEY_FILE nicht gefunden"
pvesm status --content snippets 2>/dev/null | awk 'NR>1{print $1}' | grep -qx "$SNIPPET_STORAGE" \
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
cat > "$SNIPPET_PATH" <<EOF
#cloud-config
package_update: true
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
  --agent enabled=1 --serial0 socket --vga serial0 --onboot 1

qm set "$VMID" --scsi0 "${STORAGE}:0,import-from=${IMAGE_FILE},discard=on,ssd=1,iothread=1"
qm resize "$VMID" scsi0 "$SYS_DISK"
qm set "$VMID" --scsi1 "${STORAGE}:${DATA_DISK_GB},discard=on,ssd=1,iothread=1,backup=${DATA_BACKUP}"
qm set "$VMID" --ide2 "${STORAGE}:cloudinit" --boot order=scsi0
qm set "$VMID" --ciuser "$CIUSER" --sshkeys "$SSH_KEY_FILE" --ipconfig0 ip=dhcp \
  --cicustom "vendor=${SNIPPET_STORAGE}:snippets/${SNIPPET}"

[[ -n "$CIPASSWORD" ]] && qm set "$VMID" --cipassword "$CIPASSWORD"

qm start "$VMID"
echo
echo "VM $VMID gestartet. Bootstrap läuft im Gast, Log: /var/log/audio-stack-bootstrap.log"
echo "IP ermitteln (sobald der Guest Agent läuft):  qm guest cmd $VMID network-get-interfaces"
echo "Anmeldung:  ssh ${CIUSER}@<ip>   (nur mit dem Key aus $SSH_KEY_FILE)"
