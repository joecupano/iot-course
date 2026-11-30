#!/usr/bin/env bash
# =============================================================================
# setup-mgmt-server.sh — Build the INSTRUCTOR's own IoT management server.
#
# Runs on a dedicated Ubuntu 24.04 VM that belongs to the course author (not a
# VM used to rehearse the learner labs). It performs the whole Module 2
# lab unattended except for the root-key passphrase and the signing prompt:
#
#   1. instructor/platform/host/host-setup.sh
#                                    host hardening, podman build, Quadlet,
#                                    admin accounts, chrony, nftables
#   2. root CA ceremony              instructor's OWN root CA, created with the
#                                    same image and offline-root script learners
#                                    use, in a container with --network none
#   3. iotctl import-ca              intermediate imported; container goes live
#
# Stand-alone: the management platform code is the instructor's own copy in
# instructor/platform/ (no files are shared with the learner tree), so lesson
# changes can be developed here without affecting learner material. Separation
# from learner setups also comes from: a separate VM, a distinct broker name,
# a separate root CA, and narrow ADMIN_NET / IOT_NET ranges.
#
# Safe to re-run: host-setup.sh is idempotent, an existing root CA is reused,
# and the ceremony is skipped once the intermediate has been imported.
#
# Usage:  sudo ./setup-mgmt-server.sh -c instructor-server.conf [-n]
#           -n   stop after step 1 and print the manual ceremony instructions
# =============================================================================
set -Eeuo pipefail
umask 027
trap 'echo "[x] failed at line $LINENO: $BASH_COMMAND" >&2; exit 1' ERR
log()  { printf '\033[1;36m[instructor]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -n '/^# Usage:/,/^# ====/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PLATFORM=$HERE/platform
CONFIG_FILE=""
MANUAL_CEREMONY=0
while getopts ":c:nh" o; do
  case $o in
    c) CONFIG_FILE=$OPTARG ;;
    n) MANUAL_CEREMONY=1 ;;
    h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[[ $EUID -eq 0 ]] || die "run with sudo"
[[ -n $CONFIG_FILE ]] || { usage >&2; exit 2; }
[[ -r $CONFIG_FILE ]] || die "cannot read $CONFIG_FILE"
[[ -x $PLATFORM/host/host-setup.sh && -r $PLATFORM/Containerfile ]] \
  || die "instructor platform code not found at $PLATFORM — copy the whole instructor/ directory"
CONFIG_FILE=$(realpath "$CONFIG_FILE")
CONFIG_DIR=$(dirname "$CONFIG_FILE")

# shellcheck disable=SC1090  # instructor's own local config, same as host-setup.sh
source "$CONFIG_FILE"
# Exported so host-setup.sh picks up the instructor defaults when the config
# file leaves a key out (host-setup.sh only fills in keys that are still unset).
export BROKER_FQDN="${BROKER_FQDN:-mgmt-instructor.iot.lan}"
export FIPS_PROVIDER_VERSION="${FIPS_PROVIDER_VERSION:-3.1.2}"
export ALLOW_NON_FIPS_HOST="${ALLOW_NON_FIPS_HOST:-1}"
export CHRONY_LOCAL_FALLBACK="${CHRONY_LOCAL_FALLBACK:-1}"
ROOT_CA_DIR="${ROOT_CA_DIR:-/root/iot-instructor-root-ca}"

IMAGE=localhost/iot-mgmt:fips-$FIPS_PROVIDER_VERSION
STATE=/srv/iot/state
INT=$STATE/ca/intermediate

# ------------------------------------------------------------- sanity checks
# shellcheck disable=SC1091
. /etc/os-release
[[ ${ID:-} == ubuntu && ${VERSION_ID:-} == 24.04 ]] \
  || warn "this is $PRETTY_NAME — the course is written and tested for Ubuntu 24.04"
if [[ $BROKER_FQDN == mgmt.iot.lan ]]; then
  warn "BROKER_FQDN is the course default learners use (mgmt.iot.lan). Use a distinct name such as"
  warn "mgmt-instructor.iot.lan so your devices, logs and certificates are never confused"
  warn "with a learner-style setup. Continuing in 10 s (Ctrl-C to stop)."
  sleep 10
fi
[[ $ROOT_CA_DIR == /* ]] || die "ROOT_CA_DIR must be an absolute path"
if [[ -z ${ADMIN_NET:-} || -z ${IOT_NET:-} ]]; then
  warn "ADMIN_NET and/or IOT_NET not set: they default to the whole subnet of each NIC,"
  warn "which includes every machine on that network. Set them to keep this server private."
fi

# ------------------------------------------- 1. host + container (Module 2)
log "Step 1/3 — host hardening and container build (instructor/platform/host/host-setup.sh)"
log "The 'HOST READY' text printed by host-setup.sh is informational; this script"
log "continues with the root ceremony for you."
( cd "$CONFIG_DIR" && "$PLATFORM/host/host-setup.sh" -c "$CONFIG_FILE" )

log "Waiting for the container to create the intermediate CA key and CSR"
for (( i = 0; i < 60; i++ )); do
  [[ -s $INT/intermediate.csr ]] && break
  sleep 5
done
[[ -s $INT/intermediate.csr ]] || die "no intermediate CSR after 5 minutes — check: sudo iotctl logs"

run_root() {   # offline-root inside the same image, with no network at all
  podman run --rm -it --network none --entrypoint /usr/local/sbin/offline-root \
    -v "$ROOT_CA_DIR:/root-ca:Z" "$IMAGE" "$@"
}

# ------------------------------------------------ 2. root CA ceremony
if [[ -e $INT/intermediate.crt ]]; then
  log "Step 2/3 — intermediate CA already imported; skipping the ceremony"
elif (( MANUAL_CEREMONY )); then
  cat <<EOF

Manual ceremony requested (-n). Run as root on this VM:
  install -d -m 0700 $ROOT_CA_DIR
  install -m 0644 $INT/intermediate.csr $ROOT_CA_DIR/
  podman run --rm -it --network none --entrypoint /usr/local/sbin/offline-root \\
    -v "$ROOT_CA_DIR:/root-ca:Z" $IMAGE init                       # first time only
  podman run --rm -it --network none --entrypoint /usr/local/sbin/offline-root \\
    -v "$ROOT_CA_DIR:/root-ca:Z" $IMAGE sign /root-ca/intermediate.csr
  iotctl import-ca $ROOT_CA_DIR/root_ca.crt $ROOT_CA_DIR/intermediate.crt
Then re-run this script to verify and print the summary.
EOF
  exit 0
else
  [[ -t 0 && -t 1 ]] || die "the ceremony asks for a passphrase: run from an interactive terminal, or use -n"
  log "Step 2/3 — instructor root CA ceremony (container with --network none)"
  install -d -m 0700 -o root -g root "$ROOT_CA_DIR"
  install -m 0644 "$INT/intermediate.csr" "$ROOT_CA_DIR/intermediate.csr"
  if [[ -e $ROOT_CA_DIR/root_ca.key ]]; then
    log "Reusing the existing instructor root CA in $ROOT_CA_DIR"
  else
    log "Creating the instructor root CA. Choose a passphrase of 12+ characters and keep it"
    log "somewhere safe — it is needed again whenever this server's intermediate is re-signed."
    run_root init
  fi
  log "Expected CSR SHA-256 (offline-root must print the same value):"
  log "  $(openssl req -in "$INT/intermediate.csr" -outform DER | sha256sum | cut -d' ' -f1)"
  run_root sign /root-ca/intermediate.csr
  [[ -s $ROOT_CA_DIR/intermediate.crt ]] || die "signing did not produce $ROOT_CA_DIR/intermediate.crt"

  log "Step 3/3 — importing the intermediate CA"
  /usr/local/sbin/iotctl import-ca "$ROOT_CA_DIR/root_ca.crt" "$ROOT_CA_DIR/intermediate.crt"
fi

# ------------------------------------------------------------- verify
log "Waiting for the broker and registrar to come up"
ready=0
for (( i = 0; i < 36; i++ )); do
  if podman exec iot-mgmt iotctl health >/dev/null 2>&1; then ready=1; break; fi
  sleep 5
done
(( ready )) || die "container not healthy after 3 minutes — check: sudo iotctl logs"

/usr/local/sbin/iotctl status
ROOT_FP=$(openssl x509 -in "$STATE/public/root_ca.crt" -noout -fingerprint -sha256 | cut -d= -f2)
IOT_IP=$(sed -n 's/^BROKER_IP=//p' /etc/iot-mgmt/iot-mgmt.env)

install -m 0644 /dev/null /etc/iot-mgmt/instructor.info
cat >/etc/iot-mgmt/instructor.info <<EOF
# Written by instructor/setup-mgmt-server.sh — this is the INSTRUCTOR server
role=instructor
broker_fqdn=$BROKER_FQDN
broker_ip=$IOT_IP
image=$IMAGE
fips_module=OpenSSL FIPS Provider $FIPS_PROVIDER_VERSION (CMVP #${FIPS_CMVP_CERT:-?}, FIPS ${FIPS_STANDARD:-?})
root_ca_sha256=$ROOT_FP
root_ca_dir=$ROOT_CA_DIR
configured=$(date -u +%FT%TZ)
EOF

cat <<EOF

=====================================================================
 INSTRUCTOR MANAGEMENT SERVER READY
=====================================================================
 Broker      : $BROKER_FQDN ($IOT_IP)  ports 8884 enroll / 8883 mTLS
 Image       : $IMAGE
 Root CA     : SHA-256 $ROOT_FP
 Record      : /etc/iot-mgmt/instructor.info

 1. Move the root CA off this VM (it signs nothing day to day):
      sudo tar -C $(dirname "$ROOT_CA_DIR") -czf instructor-root-ca.tgz $(basename "$ROOT_CA_DIR")
      # copy to offline media, verify, then:  sudo rm -rf $ROOT_CA_DIR
 2. As your admin user (not root):
      sudo iotctl add-operator          # MQTT operator cert in ~/.iot/
      ssh-keygen -t ecdsa -b 256 -f ~/.ssh/id_ecdsa_iot && sudo iotctl ssh-cert
      sudo iotctl provision dev-<8 hex> # bundle in ~/iot-bundles/<id>
 3. Build the device image on a Linux workstation:
      sudo ./build-device-image.sh -c instructor-device.conf
    then flash a card and drop the bundle on it:
      sudo ./write-device-card.sh -i out/<image>.img -d /dev/sdX -b ./dev-<id>
=====================================================================
EOF
