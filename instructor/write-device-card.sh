#!/usr/bin/env bash
# =============================================================================
# write-device-card.sh — Flash the instructor device image to an SD card and,
#                        optionally, place a provisioning bundle on it.
#
# Same result as Module 4 (clone the golden image, copy the bundle into the
# boot partition folder iot/), with guard rails against writing to the wrong disk.
# Stand-alone: needs no other files from the course tree.
#
#   -i IMAGE    .img or .img.xz (verified against IMAGE.sha256 when present)
#   -d DEVICE   whole SD card device, e.g. /dev/sdb or /dev/mmcblk0
#   -b BUNDLE   bundle directory from `sudo iotctl provision <id>` (optional)
#   -s          shred the local bundle copy after it is on the card
#   -y          skip the typed confirmation (scripted use; still refuses
#               system disks and non-removable devices unless FORCE=1)
#
# Usage:  sudo ./write-device-card.sh -i out/instructor-pi4-YYYYMMDD.img -d /dev/sdX [-b ./dev-3f9a2c01] [-s]
# =============================================================================
set -Eeuo pipefail
umask 077
log()  { printf '\033[1;36m[card]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
trap 'die "failed at line $LINENO: $BASH_COMMAND"' ERR

usage() { sed -n '/^#   -i/,/^# ====/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

IMAGE="" DEV="" BUNDLE="" SHRED=0 YES=0
while getopts ":i:d:b:syh" o; do
  case $o in
    i) IMAGE=$OPTARG ;; d) DEV=$OPTARG ;; b) BUNDLE=$OPTARG ;;
    s) SHRED=1 ;; y) YES=1 ;; h) usage; exit 0 ;; *) usage >&2; exit 2 ;;
  esac
done
[[ $EUID -eq 0 ]] || die "run with sudo"
[[ -n $IMAGE && -n $DEV ]] || { usage >&2; exit 2; }
[[ -r $IMAGE ]] || die "cannot read $IMAGE"
[[ -b $DEV ]] || die "$DEV is not a block device"
[[ $(lsblk -dno TYPE "$DEV") == disk ]] || die "$DEV is not a whole disk (give /dev/sdX, not /dev/sdX1)"

# ---------------------------------------------------------------- bundle
BUNDLE_FILES=(device-id enroll-token root_ca.crt ssh_user_ca.pub broker.conf)
if [[ -n $BUNDLE ]]; then
  [[ -d $BUNDLE ]] || die "bundle $BUNDLE is not a directory"
  for f in "${BUNDLE_FILES[@]}"; do [[ -r $BUNDLE/$f ]] || die "bundle incomplete: $BUNDLE/$f missing"; done
  BUNDLE_ID=$(tr -d '[:space:]' <"$BUNDLE/device-id")
  [[ $BUNDLE_ID =~ ^dev-[0-9a-f]{8}$ ]] || die "bundle device-id '$BUNDLE_ID' is invalid"
  # Show which server this bundle belongs to (parsed, never sourced).
  BUNDLE_FQDN=$(sed -n 's/^BROKER_FQDN=\([A-Za-z0-9.-]*\)$/\1/p' "$BUNDLE/broker.conf")
  BUNDLE_IP=$(sed -n 's/^BROKER_IP=\([0-9.]*\)$/\1/p' "$BUNDLE/broker.conf")
  log "Bundle $BUNDLE_ID → $BUNDLE_FQDN ($BUNDLE_IP)"
  [[ $BUNDLE_FQDN == mgmt.iot.lan ]] && warn "bundle points at the COURSE default name mgmt.iot.lan — is this a learner-style server's bundle?"
fi

# ------------------------------------------------------------ image hash
if [[ -r $IMAGE.sha256 ]]; then
  log "Verifying $(basename "$IMAGE") against $(basename "$IMAGE").sha256"
  ( cd "$(dirname "$IMAGE")" && sha256sum -c --quiet "$(basename "$IMAGE").sha256" ) || die "image hash mismatch"
elif [[ $IMAGE == *.xz && -r ${IMAGE%.xz}.sha256 ]]; then
  log "Verifying decompressed image against $(basename "${IMAGE%.xz}").sha256"
  want=$(cut -d' ' -f1 "${IMAGE%.xz}.sha256")
  [[ $(xz -dc "$IMAGE" | sha256sum | cut -d' ' -f1) == "$want" ]] || die "image hash mismatch"
else
  warn "no .sha256 next to the image — writing it unverified"
fi

# --------------------------------------------------- target disk checks
# Never touch a disk that holds a mounted system filesystem.
for mp in / /boot /boot/efi /home /usr /var; do
  src=$(findmnt -no SOURCE "$mp" 2>/dev/null || true)
  [[ -n $src ]] || continue
  parent=$(lsblk -no PKNAME "$src" 2>/dev/null | head -n1 || true)
  if [[ /dev/$parent == "$DEV" || $src == "$DEV" ]]; then die "$DEV holds $mp — refusing"; fi
done
RM=$(lsblk -dno RM "$DEV" | tr -d ' ')
TRAN=$(lsblk -dno TRAN "$DEV" | tr -d ' ')
if [[ $RM != 1 && $TRAN != usb && $TRAN != mmc && $DEV != /dev/mmcblk* ]]; then
  [[ ${FORCE:-0} == 1 ]] || die "$DEV is not removable (RM=$RM TRAN=${TRAN:-?}); FORCE=1 to override"
fi
if [[ $IMAGE == *.xz ]]; then
  IMG_BYTES=$(xz --robot --list "$IMAGE" | awk '$1=="totals"{print $5}')
else
  IMG_BYTES=$(stat -c %s "$IMAGE")
fi
DEV_BYTES=$(blockdev --getsize64 "$DEV")
(( DEV_BYTES >= IMG_BYTES )) || die "$DEV ($DEV_BYTES bytes) is smaller than the image ($IMG_BYTES bytes)"

lsblk -o NAME,SIZE,TYPE,TRAN,RM,MODEL,MOUNTPOINTS "$DEV"
if (( ! YES )); then
  [[ -t 0 ]] || die "not interactive: use -y"
  read -r -p "ALL DATA on $DEV will be erased. Type the device name ($(basename "$DEV")) to continue: " a
  [[ $a == "$(basename "$DEV")" ]] || die "aborted"
fi

# ------------------------------------------------------------------ write
while read -r part; do
  [[ $part == "$DEV" ]] && continue
  if findmnt -rno TARGET "$part" >/dev/null 2>&1; then umount "$part"; fi
done < <(lsblk -lnpo NAME "$DEV")

log "Writing $(basename "$IMAGE") to $DEV"
if [[ $IMAGE == *.xz ]]; then
  xz -dc "$IMAGE" | dd of="$DEV" bs=4M conv=fsync iflag=fullblock status=progress
else
  dd if="$IMAGE" of="$DEV" bs=4M conv=fsync status=progress
fi
sync
partprobe "$DEV" 2>/dev/null || blockdev --rereadpt "$DEV" 2>/dev/null || true
command -v udevadm >/dev/null && udevadm settle 2>/dev/null || true

if [[ -n $BUNDLE ]]; then
  BOOTPART=""
  for (( i = 0; i < 20; i++ )); do
    BOOTPART=$(lsblk -lnpo NAME,TYPE "$DEV" | awk '$2=="part"{print $1; exit}')
    [[ -n $BOOTPART && -b $BOOTPART ]] && break
    sleep 0.5
  done
  [[ -n $BOOTPART ]] || die "boot partition on $DEV did not appear"
  [[ $(lsblk -no FSTYPE "$BOOTPART") == vfat ]] || die "$BOOTPART is not the FAT boot partition"
  MNT=$(mktemp -d)
  mount "$BOOTPART" "$MNT"
  install -d "$MNT/iot"
  for f in "${BUNDLE_FILES[@]}"; do install -m 0600 "$BUNDLE/$f" "$MNT/iot/$f"; done
  sync; umount "$MNT"; rmdir "$MNT"
  log "Bundle $BUNDLE_ID placed in bootfs/iot/"
  if (( SHRED )); then
    shred -u "$BUNDLE/enroll-token" 2>/dev/null || rm -f "$BUNDLE/enroll-token"
    rm -rf "$BUNDLE"
    log "Local bundle copy destroyed"
  else
    warn "delete the local bundle now that it is on the card: shred -u $BUNDLE/enroll-token && rm -rf $BUNDLE"
  fi
fi

log "Done. Insert the card in the Pi and power it on."
[[ -n $BUNDLE ]] && log "On the server: sudo iotctl pending   (compare the CSR key fingerprint), then: sudo iotctl approve $BUNDLE_ID"
exit 0
