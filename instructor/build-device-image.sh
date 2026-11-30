#!/usr/bin/env bash
# =============================================================================
# build-device-image.sh — Build the INSTRUCTOR's Raspberry Pi 4 golden image
#                         offline, on a Linux workstation, without a Pi.
#
# Produces the same result as the Module 3 lab (Steps 2–9), scripted:
#   * Raspberry Pi OS Lite (64-bit), hash-verified, optionally fully upgraded
#   * mosquitto-clients, jq, nftables
#   * OpenSSL FIPS Provider built from the hash-verified, unmodified source
#     (`./Configure enable-fips && make`) natively for arm64 inside the image
#     (qemu user emulation on x86-64), only providers/fips.so kept
#   * /etc/iot/{fips.so.sha256,fips.version,openssl-fips.cnf}, and
#     iot-firstboot.sh with its two units (enabled) from the instructor's own
#     copy in instructor/device/ — stand-alone, nothing shared with the learner tree
#   * identity phase run once as a self-test (FIPS KATs, provider version,
#     MD5 refused), then everything it created is removed again
#   * locked iotadmin account; the instructor's key-only login; Module 3 firewall
#   * sealed: no device key, SSH host keys, machine-id, bundle, logs
#   * build tools purged; pre-flight checklist enforced
#
# Differences from the learner-built image (all deliberate):
#   * instructor account with an SSH key instead of a learner password account
#   * first-boot user wizard, cloud-init and Raspberry Pi OS's SSH host-key
#     regeneration are disabled (a never-booted image would otherwise run them;
#     the host-key job could delete the ECDSA key iot-identity creates)
#
# Requirements (host): Linux x86-64 or arm64, root, ~10 GB free in WORK_DIR,
#   losetup parted e2fsck resize2fs curl xz file; on x86-64 also qemu-user-static
#   (Ubuntu: apt install qemu-user-static binfmt-support parted xz-utils file).
#
# Usage:  sudo ./build-device-image.sh -c instructor-device.conf
# =============================================================================
set -Eeuo pipefail
umask 022    # files placed inside the image need normal permissions
log()  { printf '\033[1;36m[image]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
trap 'die "failed at line $LINENO: $BASH_COMMAND"' ERR

usage() { sed -n '/^# Usage:/,/^# ====/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DEVICE_SRC=$HERE/device
CONFIG_FILE=""
while getopts ":c:h" o; do
  case $o in
    c) CONFIG_FILE=$OPTARG ;;
    h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ $EUID -eq 0 ]] || die "run with sudo (loop devices, mounts and chroot need root)"
[[ -n $CONFIG_FILE ]] || { usage >&2; exit 2; }
[[ -r $CONFIG_FILE ]] || die "cannot read $CONFIG_FILE"
for f in iot-firstboot.sh iot-identity.service iot-enroll.service openssl-fips.cnf; do
  [[ -r $DEVICE_SRC/$f ]] || die "missing $DEVICE_SRC/$f — copy the whole instructor/ directory"
done
CONFIG_FILE=$(realpath "$CONFIG_FILE")
cd "$(dirname "$CONFIG_FILE")"          # relative paths in the config are relative to it

# shellcheck disable=SC1090  # instructor's own local config
source "$CONFIG_FILE"
: "${PIOS_IMAGE_URL:=}"
: "${PIOS_IMAGE_FILE:=}"
: "${PIOS_IMAGE_SHA256:=}"
: "${APT_UPGRADE:=1}"
: "${FIPS_PROVIDER_VERSION:=3.0.9}"
: "${FIPS_SRC_SHA256:=eb1ab04781474360f77c318ab89d8c5a03abc38e63d65a603cabbf1b00a1dc90}"
: "${FIPS_CMVP_CERT:=4282}"
: "${FIPS_STANDARD:=140-2}"
: "${FIPS_SO_PREBUILT:=}"
: "${INSTRUCTOR_USER:=instructor}"
: "${INSTRUCTOR_PUBKEY:?set INSTRUCTOR_PUBKEY to your SSH public key file}"
: "${LAB_NET:?set LAB_NET (who may SSH to the Pi before it registers)}"
: "${IMAGE_NAME:=instructor-pi4-$(date +%Y%m%d)}"
: "${WORK_DIR:=./work}"
: "${OUT_DIR:=./out}"
: "${IMAGE_GROW_MB:=2048}"
: "${COMPRESS:=0}"
: "${BUILD_JOBS:=$(nproc)}"

# The config may use ~ for the invoking user's home (we run under sudo).
USER_HOME=$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)
INSTRUCTOR_PUBKEY=${INSTRUCTOR_PUBKEY/#\~/$USER_HOME}
FIPS_SO_PREBUILT=${FIPS_SO_PREBUILT/#\~/$USER_HOME}
PIOS_IMAGE_FILE=${PIOS_IMAGE_FILE/#\~/$USER_HOME}

# ------------------------------------------------------------- validation
[[ $INSTRUCTOR_USER =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "INSTRUCTOR_USER '$INSTRUCTOR_USER' is not a valid username"
[[ $INSTRUCTOR_USER != iotadmin && $INSTRUCTOR_USER != root ]] || die "INSTRUCTOR_USER must not be iotadmin or root"
[[ -r $INSTRUCTOR_PUBKEY ]] || die "cannot read INSTRUCTOR_PUBKEY $INSTRUCTOR_PUBKEY"
ssh-keygen -l -f "$INSTRUCTOR_PUBKEY" >/dev/null 2>&1 || die "$INSTRUCTOR_PUBKEY is not an SSH public key"
grep -q '^ssh-ed25519 ' "$INSTRUCTOR_PUBKEY" \
  && warn "INSTRUCTOR_PUBKEY is Ed25519; the course avoids Ed25519 — consider: ssh-keygen -t ecdsa -b 384"
[[ $LAB_NET =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] || die "LAB_NET must look like 10.30.99.0/24"
[[ $FIPS_PROVIDER_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "bad FIPS_PROVIDER_VERSION"
[[ $FIPS_SRC_SHA256 =~ ^[0-9a-f]{64}$ ]] || die "FIPS_SRC_SHA256 must be 64 lowercase hex characters"
[[ $IMAGE_NAME =~ ^[A-Za-z0-9._-]+$ ]] || die "bad IMAGE_NAME"
[[ -n $PIOS_IMAGE_FILE || -n $PIOS_IMAGE_URL ]] || die "set PIOS_IMAGE_URL or PIOS_IMAGE_FILE"
[[ -z $PIOS_IMAGE_SHA256 || $PIOS_IMAGE_SHA256 =~ ^[0-9a-f]{64}$ ]] || die "PIOS_IMAGE_SHA256 must be 64 lowercase hex characters"
[[ $FIPS_STANDARD == 140-2 ]] && warn "FIPS 140-2 module: on the CMVP Historical list since 2026-09-21 (course choice for learning)"

for t in losetup parted e2fsck resize2fs curl xz file sha256sum chroot mount umount; do
  command -v "$t" >/dev/null || die "missing host tool: $t"
done
case $(uname -m) in
  aarch64) ;;   # native: no emulation needed
  x86_64)
    [[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]] \
      || die "arm64 emulation not registered — apt install qemu-user-static binfmt-support"
    grep -q '^flags:.*F' /proc/sys/fs/binfmt_misc/qemu-aarch64 \
      || die "qemu-aarch64 binfmt lacks the F (fix-binary) flag; use Ubuntu 22.04+'s qemu-user-static" ;;
  *) die "unsupported build host architecture $(uname -m)" ;;
esac

mkdir -p "$WORK_DIR" "$OUT_DIR"
WORK_DIR=$(realpath "$WORK_DIR"); OUT_DIR=$(realpath "$OUT_DIR")
IMG=$WORK_DIR/$IMAGE_NAME.img
ROOT=$WORK_DIR/rootfs
FIPS_WORK=$WORK_DIR/fips-$FIPS_PROVIDER_VERSION
BUILD_MNT=/mnt/iot-build                    # FIPS build tree, bind-mounted into the image
LOOP=""
BUILD_LOG=$WORK_DIR/$IMAGE_NAME.build.log
: >"$BUILD_LOG"

# ---------------------------------------------------------------- cleanup
cleanup() {
  local rc=$?
  trap - ERR
  if mountpoint -q "$ROOT" 2>/dev/null; then
    umount -R "$ROOT" 2>/dev/null || { sleep 2; umount -lR "$ROOT" 2>/dev/null || true; }
  fi
  [[ -n $LOOP ]] && losetup -d "$LOOP" 2>/dev/null || true
  if (( rc != 0 )); then
    warn "build FAILED — $IMG is incomplete; delete it. Build log: $BUILD_LOG"
  fi
}
trap cleanup EXIT

in_chroot() {
  chroot "$ROOT" /usr/bin/env -i HOME=/root LANG=C.UTF-8 TERM=dumb \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    DEBIAN_FRONTEND=noninteractive "$@"
}
pkg_list() { in_chroot dpkg-query -W -f='${Package}\n' | sort; }

# ------------------------------------------------------- 1. base image
if [[ -n $PIOS_IMAGE_FILE ]]; then
  SRC_IMG=$(realpath "$PIOS_IMAGE_FILE")
  [[ -r $SRC_IMG ]] || die "cannot read $SRC_IMG"
  [[ -n $PIOS_IMAGE_SHA256 ]] || die "set PIOS_IMAGE_SHA256 for a local PIOS_IMAGE_FILE"
else
  SRC_IMG=$WORK_DIR/$(basename "$PIOS_IMAGE_URL")
  if [[ ! -s $SRC_IMG ]]; then
    log "Downloading $(basename "$SRC_IMG")"
    curl -fL --retry 3 -o "$SRC_IMG.part" "$PIOS_IMAGE_URL"; mv "$SRC_IMG.part" "$SRC_IMG"
  fi
  if [[ -z $PIOS_IMAGE_SHA256 ]]; then
    PIOS_IMAGE_SHA256=$(curl -fsSL "$PIOS_IMAGE_URL.sha256" | awk '{print $1}')
    [[ $PIOS_IMAGE_SHA256 =~ ^[0-9a-f]{64}$ ]] || die "could not fetch $PIOS_IMAGE_URL.sha256 — set PIOS_IMAGE_SHA256"
    warn "PIOS_IMAGE_SHA256 not pinned; using the value published next to the image:"
    warn "  $PIOS_IMAGE_SHA256 — check it against raspberrypi.com and pin it in the config"
  fi
fi
log "Verifying base image SHA-256"
echo "$PIOS_IMAGE_SHA256  $SRC_IMG" | sha256sum -c --quiet - || die "base image hash mismatch — delete $SRC_IMG and retry"

log "Preparing $IMG (+${IMAGE_GROW_MB} MB)"
rm -f "$IMG"
case $SRC_IMG in
  *.xz) xz -dc "$SRC_IMG" >"$IMG" ;;
  *.img) cp --sparse=always "$SRC_IMG" "$IMG" ;;
  *) die "base image must be .img or .img.xz" ;;
esac
truncate -s "+${IMAGE_GROW_MB}M" "$IMG"
parted -s "$IMG" resizepart 2 100%

LOOP=$(losetup -fP --show "$IMG")
for (( i = 0; i < 20; i++ )); do [[ -b ${LOOP}p2 ]] && break; sleep 0.5; done
[[ -b ${LOOP}p1 && -b ${LOOP}p2 ]] || die "partitions of $LOOP did not appear"
rc=0; e2fsck -fy "${LOOP}p2" >>"$BUILD_LOG" 2>&1 || rc=$?
(( rc <= 1 )) || die "e2fsck failed on the root partition (exit $rc)"
resize2fs "${LOOP}p2" >>"$BUILD_LOG" 2>&1

mkdir -p "$ROOT"
mount "${LOOP}p2" "$ROOT"
[[ -d $ROOT/boot/firmware ]] || die "no /boot/firmware in the image — Raspberry Pi OS Bookworm or later required"
mount "${LOOP}p1" "$ROOT/boot/firmware"
[[ $(in_chroot uname -m) == aarch64 ]] || die "image is not 64-bit (arm64) Raspberry Pi OS"
BASE_OS=$(sed -n 's/^PRETTY_NAME=//p' "$ROOT/etc/os-release" | tr -d '"')
log "Base OS: $BASE_OS"

# ------------------------------------------------- 2. chroot environment
mount -t proc proc "$ROOT/proc"
mount -t sysfs sys "$ROOT/sys"
mount --bind /dev "$ROOT/dev"
mount --bind /dev/pts "$ROOT/dev/pts"
# Name resolution for apt; the image's own resolv.conf is restored before sealing.
if [[ -e $ROOT/etc/resolv.conf || -L $ROOT/etc/resolv.conf ]]; then
  mv "$ROOT/etc/resolv.conf" "$ROOT/etc/resolv.conf.iot-build"
fi
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"
# Packages must not start services inside the build chroot.
printf '#!/bin/sh\nexit 101\n' >"$ROOT/usr/sbin/policy-rc.d"; chmod 0755 "$ROOT/usr/sbin/policy-rc.d"
[[ -e $ROOT/etc/ld.so.preload ]] && mv "$ROOT/etc/ld.so.preload" "$ROOT/etc/ld.so.preload.iot-build"

restore_chroot_files() {
  rm -f "$ROOT/usr/sbin/policy-rc.d" "$ROOT/etc/resolv.conf"
  [[ -e $ROOT/etc/resolv.conf.iot-build || -L $ROOT/etc/resolv.conf.iot-build ]] \
    && mv "$ROOT/etc/resolv.conf.iot-build" "$ROOT/etc/resolv.conf"
  [[ -e $ROOT/etc/ld.so.preload.iot-build ]] && mv "$ROOT/etc/ld.so.preload.iot-build" "$ROOT/etc/ld.so.preload"
  return 0
}

# --------------------------------------------------------- 3. packages
log "apt: update$([[ $APT_UPGRADE == 1 ]] && echo ' and full-upgrade') (slow under emulation; output in $BUILD_LOG)"
in_chroot apt-get -q update >>"$BUILD_LOG" 2>&1
if [[ $APT_UPGRADE == 1 ]]; then
  in_chroot apt-get -q -y -o Dpkg::Options::=--force-confold full-upgrade >>"$BUILD_LOG" 2>&1
fi
in_chroot apt-get -q -y install --no-install-recommends mosquitto-clients jq nftables >>"$BUILD_LOG" 2>&1
pkg_list >"$WORK_DIR/pkgs.runtime"

# --------------------------------------------------- 4. FIPS provider
FIPS_SO=$WORK_DIR/fips.so
if [[ -n $FIPS_SO_PREBUILT ]]; then
  log "Using pre-built fips.so: $FIPS_SO_PREBUILT"
  cp "$FIPS_SO_PREBUILT" "$FIPS_SO"
else
  TARBALL=openssl-$FIPS_PROVIDER_VERSION.tar.gz
  mkdir -p "$FIPS_WORK"
  if [[ ! -s $FIPS_WORK/$TARBALL ]]; then
    log "Downloading $TARBALL"
    curl -fL --retry 3 -o "$FIPS_WORK/$TARBALL.part" \
      "https://github.com/openssl/openssl/releases/download/openssl-$FIPS_PROVIDER_VERSION/$TARBALL"
    mv "$FIPS_WORK/$TARBALL.part" "$FIPS_WORK/$TARBALL"
  fi
  echo "$FIPS_SRC_SHA256  $FIPS_WORK/$TARBALL" | sha256sum -c --quiet - \
    || die "$TARBALL does not match the validated source hash — delete it and retry"
  # Always build from a fresh, unmodified extraction.
  rm -rf "$FIPS_WORK/openssl-$FIPS_PROVIDER_VERSION"
  tar -C "$FIPS_WORK" -xzf "$FIPS_WORK/$TARBALL"

  log "Installing build tools inside the image (removed again afterwards)"
  in_chroot apt-get -q -y install --no-install-recommends build-essential perl >>"$BUILD_LOG" 2>&1
  mkdir -p "$ROOT$BUILD_MNT"
  mount --bind "$FIPS_WORK" "$ROOT$BUILD_MNT"
  log "Building OpenSSL $FIPS_PROVIDER_VERSION with enable-fips for arm64 (-j$BUILD_JOBS)."
  log "Under emulation this takes 30–90 minutes. Progress: tail -f $BUILD_LOG"
  in_chroot sh -c "cd $BUILD_MNT/openssl-$FIPS_PROVIDER_VERSION && ./Configure enable-fips && make -j$BUILD_JOBS" \
    >>"$BUILD_LOG" 2>&1
  cp "$FIPS_WORK/openssl-$FIPS_PROVIDER_VERSION/providers/fips.so" "$FIPS_SO"
  umount "$ROOT$BUILD_MNT"; rmdir "$ROOT$BUILD_MNT"

  # Remove exactly the packages the build pulled in.
  mapfile -t BUILD_PKGS < <(comm -13 "$WORK_DIR/pkgs.runtime" <(pkg_list))
  if (( ${#BUILD_PKGS[@]} )); then
    log "Purging ${#BUILD_PKGS[@]} build-only packages"
    in_chroot apt-get -q -y purge "${BUILD_PKGS[@]}" >>"$BUILD_LOG" 2>&1
  fi
fi
file -b "$FIPS_SO" | grep -q 'ELF 64-bit.*ARM aarch64' || die "fips.so is not an arm64 shared object: $(file -b "$FIPS_SO")"
FIPS_SO_SHA=$(sha256sum "$FIPS_SO" | cut -d' ' -f1)

# Module 3 Step 4: install the module and record its fingerprint.
MODDIR=$(in_chroot sh -c 'OPENSSL_CONF=/dev/null openssl version -m' | sed -E 's/.*"(.*)"/\1/')
[[ $MODDIR == /* ]] || die "could not determine the image's OpenSSL modules directory"
install -m 0644 "$FIPS_SO" "$ROOT$MODDIR/fips.so"
install -d -m 0755 "$ROOT/etc/iot"
echo "$FIPS_SO_SHA" >"$ROOT/etc/iot/fips.so.sha256"
echo "$FIPS_PROVIDER_VERSION" >"$ROOT/etc/iot/fips.version"
chmod 0644 "$ROOT/etc/iot/fips.so.sha256" "$ROOT/etc/iot/fips.version"
log "fips.so installed at $MODDIR/fips.so (SHA-256 $FIPS_SO_SHA)"

# ------------------------------------------------- 5. device files (Step 5)
install -m 0644 "$DEVICE_SRC/openssl-fips.cnf"     "$ROOT/etc/iot/openssl-fips.cnf"
install -m 0755 "$DEVICE_SRC/iot-firstboot.sh"     "$ROOT/usr/local/sbin/iot-firstboot.sh"
install -m 0644 "$DEVICE_SRC/iot-identity.service" "$ROOT/etc/systemd/system/iot-identity.service"
install -m 0644 "$DEVICE_SRC/iot-enroll.service"   "$ROOT/etc/systemd/system/iot-enroll.service"
in_chroot systemctl enable iot-identity.service iot-enroll.service >>"$BUILD_LOG" 2>&1

# ------------------------------------------- 6. self-test (Step 6)
log "Self-test: running the identity phase inside the image"
SELFTEST=$(in_chroot /usr/local/sbin/iot-firstboot.sh identity 2>&1) \
  || { printf '%s\n' "$SELFTEST" >&2; die "identity phase failed inside the image"; }
printf '%s\n' "$SELFTEST" | tee -a "$BUILD_LOG"
grep -q "FIPS provider $FIPS_PROVIDER_VERSION active" <<<"$SELFTEST" || die "self-test did not report FIPS provider $FIPS_PROVIDER_VERSION active"
# Tamper check: a wrong recorded hash must stop the identity phase.
cp "$ROOT/etc/iot/fips.so.sha256" "$WORK_DIR/fips.so.sha256.bak"
printf '%064d\n' 0 >"$ROOT/etc/iot/fips.so.sha256"
if in_chroot /usr/local/sbin/iot-firstboot.sh identity >>"$BUILD_LOG" 2>&1; then
  die "tamper test: identity phase accepted a wrong fips.so hash"
fi
install -m 0644 "$WORK_DIR/fips.so.sha256.bak" "$ROOT/etc/iot/fips.so.sha256"
log "Tamper test passed (wrong module hash fails closed)"

# --------------------------------------------- 7. accounts (Step 7)
if ! in_chroot id iotadmin >/dev/null 2>&1; then
  in_chroot useradd -m -s /bin/bash iotadmin
fi
in_chroot passwd -l iotadmin >/dev/null

if ! in_chroot id "$INSTRUCTOR_USER" >/dev/null 2>&1; then
  in_chroot useradd -m -s /bin/bash "$INSTRUCTOR_USER"
fi
in_chroot usermod -aG sudo,adm,systemd-journal "$INSTRUCTOR_USER"
in_chroot passwd -l "$INSTRUCTOR_USER" >/dev/null       # key-only login
IHOME=$(in_chroot getent passwd "$INSTRUCTOR_USER" | cut -d: -f6)
install -d -m 0700 "$ROOT$IHOME/.ssh"
install -m 0600 "$INSTRUCTOR_PUBKEY" "$ROOT$IHOME/.ssh/authorized_keys"
in_chroot chown -R "$INSTRUCTOR_USER:$INSTRUCTOR_USER" "$IHOME/.ssh"
printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$INSTRUCTOR_USER" >"$ROOT/etc/sudoers.d/090-iot-instructor"
chmod 0440 "$ROOT/etc/sudoers.d/090-iot-instructor"
in_chroot visudo -cf /etc/sudoers.d/090-iot-instructor >/dev/null || die "sudoers file invalid"
# Raspberry Pi OS ships a placeholder 'pi' account for its rename wizard; lock it.
if [[ $INSTRUCTOR_USER != pi ]] && in_chroot id pi >/dev/null 2>&1; then
  in_chroot usermod -L -s /usr/sbin/nologin pi
fi

# ------------------------------- first-boot behaviour of a never-booted image
unit_exists() { [[ -e $ROOT/lib/systemd/system/$1 || -e $ROOT/usr/lib/systemd/system/$1 ]]; }
# Interactive user wizard (would block the console waiting for a new user).
if unit_exists userconfig.service; then
  in_chroot systemctl disable userconfig.service >>"$BUILD_LOG" 2>&1 || true
  in_chroot systemctl mask userconfig.service >>"$BUILD_LOG" 2>&1
fi
rm -f "$ROOT/etc/ssh/sshd_config.d/rename_user.conf"
# Pi OS deletes ALL host keys at first boot and runs ssh-keygen -A. Ordering
# against iot-identity.service is undefined, so it could delete the ECDSA key
# the device registers with. iot-identity creates the only host key we need.
if unit_exists regenerate_ssh_host_keys.service; then
  in_chroot systemctl disable regenerate_ssh_host_keys.service >>"$BUILD_LOG" 2>&1 || true
fi
# Newer images configure users through cloud-init; our accounts are baked in.
[[ -d $ROOT/etc/cloud ]] && touch "$ROOT/etc/cloud/cloud-init.disabled"
in_chroot systemctl enable ssh.service >>"$BUILD_LOG" 2>&1

# ------------------------------------------------------ 8. firewall (Step 8)
cat >"$ROOT/etc/nftables.conf" <<EOF
#!/usr/sbin/nft -f
# Written by instructor/build-device-image.sh (same rules as Module 3 Step 8)
flush ruleset
table inet filter {
  chain input {
    type filter hook input priority filter; policy drop;
    iif "lo" accept
    ct state established,related accept
    ct state invalid drop
    icmp type { echo-request, destination-unreachable, time-exceeded } accept
    icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-advert, destination-unreachable, packet-too-big, time-exceeded } accept
    udp dport 68 accept                                   # DHCP replies
    ip saddr $LAB_NET tcp dport 22 accept                 # pre-registration SSH (instructor bench only)
  }
  chain forward { type filter hook forward priority filter; policy drop; }
  chain output  { type filter hook output priority filter; policy accept; }
}
EOF
chmod 0755 "$ROOT/etc/nftables.conf"
in_chroot systemctl enable nftables.service >>"$BUILD_LOG" 2>&1

# -------------------------------------------------------- 9. seal (Step 9)
log "Sealing the image"
in_chroot apt-get -q clean
restore_chroot_files
find "$ROOT/etc/iot" -mindepth 1 ! -name fips.so.sha256 ! -name fips.version ! -name openssl-fips.cnf -delete
rm -f "$ROOT"/etc/ssh/ssh_host_* "$ROOT/etc/ssh/sshd_config.d/10-iot.conf"
rm -rf "$ROOT/boot/firmware/iot"
: >"$ROOT/etc/machine-id"
[[ -f $ROOT/var/lib/dbus/machine-id && ! -L $ROOT/var/lib/dbus/machine-id ]] && rm -f "$ROOT/var/lib/dbus/machine-id"
rm -rf "$ROOT"/var/log/journal/*
find "$ROOT/var/log" -type f \( -name '*.log' -o -name '*.gz' -o -name '*.[0-9]' \) -exec truncate -s 0 {} + 2>/dev/null || true
rm -f "$ROOT/root/.bash_history" "$ROOT$IHOME/.bash_history"
rm -rf "${ROOT:?}"/tmp/* "${ROOT:?}"/var/tmp/*

# ------------------------------------------------ pre-flight checklist
log "Pre-flight checklist"
fail=0
check() { if eval "$2"; then printf '  [ok]   %s\n' "$1"; else printf '  [FAIL] %s\n' "$1"; fail=1; fi; }
WANTS=$ROOT/etc/systemd/system/multi-user.target.wants
check "iot-identity.service enabled"          "[[ -L $WANTS/iot-identity.service ]]"
check "iot-enroll.service enabled"            "[[ -L $WANTS/iot-enroll.service ]]"
check "/etc/iot holds exactly the 3 image files" \
  "[[ \$(ls -A '$ROOT/etc/iot' | sort | tr '\n' ' ') == 'fips.so.sha256 fips.version openssl-fips.cnf ' ]]"
check "no device private key"                 "[[ ! -e $ROOT/etc/iot/device.key ]]"
check "no SSH host keys"                      "! compgen -G '$ROOT/etc/ssh/ssh_host_*' >/dev/null"
check "machine-id empty"                      "[[ ! -s $ROOT/etc/machine-id ]]"
check "no bundle on the boot partition"       "[[ ! -e $ROOT/boot/firmware/iot ]]"
check "iotadmin exists"                       "grep -q '^iotadmin:' $ROOT/etc/passwd"
check "fips.so matches the recorded hash"     "[[ \$(sha256sum '$ROOT$MODDIR/fips.so' | cut -d' ' -f1) == \$(cat '$ROOT/etc/iot/fips.so.sha256') ]]"
check "no build chroot leftovers"             "[[ ! -e $ROOT/usr/sbin/policy-rc.d && ! -e $ROOT$BUILD_MNT ]]"
(( fail == 0 )) || die "pre-flight checklist failed"
IMG_OPENSSL=$(in_chroot sh -c 'OPENSSL_CONF=/dev/null openssl version')

# ------------------------------------------------------------- 10. output
sync
umount -R "$ROOT"
losetup -d "$LOOP"; LOOP=""
mv "$IMG" "$OUT_DIR/$IMAGE_NAME.img"
( cd "$OUT_DIR" && sha256sum "$IMAGE_NAME.img" >"$IMAGE_NAME.img.sha256" )
IMG_SHA=$(cut -d' ' -f1 "$OUT_DIR/$IMAGE_NAME.img.sha256")

cat >"$OUT_DIR/$IMAGE_NAME.IMAGE-INFO.txt" <<EOF
Image:            $IMAGE_NAME.img
SHA-256:          $IMG_SHA
Purpose:          COURSE AUTHOR development image — not for learner use
Created by:       ${SUDO_USER:-root} with instructor/build-device-image.sh
Date:             $(date -u +%FT%TZ)
Base image:       $(basename "$SRC_IMG")  (SHA-256 $PIOS_IMAGE_SHA256)
Base OS:          $BASE_OS
System OpenSSL:   $IMG_OPENSSL
FIPS module:      OpenSSL FIPS Provider $FIPS_PROVIDER_VERSION (FIPS $FIPS_STANDARD, CMVP #$FIPS_CMVP_CERT)
fips.so path:     $MODDIR/fips.so
fips.so SHA-256:  $FIPS_SO_SHA
Services:         iot-identity.service, iot-enroll.service, ssh, nftables (enabled)
Accounts:         $INSTRUCTOR_USER (SSH key only, passwordless sudo), iotadmin (locked)
Pre-reg SSH from: $LAB_NET
Notes:            Contains no device keys, SSH host keys, machine-id, or tokens.
                  Self-test and tamper test passed at build time.
EOF

if [[ $COMPRESS == 1 ]]; then
  log "Compressing (xz)"
  xz -T0 -k -f "$OUT_DIR/$IMAGE_NAME.img"
fi
chown -R "${SUDO_USER:-root}:" "$OUT_DIR" 2>/dev/null || true

cat <<EOF

=====================================================================
 INSTRUCTOR DEVICE IMAGE READY
=====================================================================
 $OUT_DIR/$IMAGE_NAME.img
 SHA-256  $IMG_SHA
 Info     $OUT_DIR/$IMAGE_NAME.IMAGE-INFO.txt

 Next: on the instructor server  sudo iotctl provision dev-<8 hex>
       copy ~/iot-bundles/<id> here, then:
       sudo $HERE/write-device-card.sh -i $OUT_DIR/$IMAGE_NAME.img -d /dev/sdX -b ./<id>
=====================================================================
EOF
