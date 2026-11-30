#!/usr/bin/env bash
# =============================================================================
# iot-firstboot.sh — Raspberry Pi IoT device: identity and first-time
#                    registration with the IoT management server.
#
# Installed at /usr/local/sbin/iot-firstboot.sh and run by two systemd units:
#
#   iot-identity.service  ->  iot-firstboot.sh identity   (EVERY boot)
#       1. FIPS power-up: verify the FIPS module file, run its self-tests,
#          confirm only the FIPS provider performs cryptography.
#       2. Create the device private key (once). It never leaves the device.
#       3. Create the SSH host key (once) — removed when the golden image is made,
#          so every device gets its own.
#
#   iot-enroll.service    ->  iot-firstboot.sh enroll     (until enrolled)
#       4. Import the per-device bundle from the SD card's boot partition.
#       5. Point the clock at the management server and wait for time sync.
#       6. Build a CSR, prove the one-time token with HMAC-SHA-256, send the
#          request over TLS (port 8884), wait for operator approval.
#       7. Check everything that comes back, install the certificates,
#          lock SSH down, destroy the token.
#       8. Prove it worked: publish "enrolled" over mutual TLS (port 8883).
#
# All cryptography done by this script (key generation, CSR, HMAC, TLS) runs
# through OpenSSL configured to use ONLY the FIPS provider (see fips()).
#
# Test/override knobs (normally left alone): IOT_DIR, BUNDLE_DIR, SSH_DIR,
# HOSTS_FILE, FIPS_SO, IOT_SKIP_TIMESYNC=1, IOT_TEST_MODE=1 (no systemctl).
# =============================================================================
set -Eeuo pipefail
umask 077

PHASE="${1:-}"
IOT_DIR="${IOT_DIR:-/etc/iot}"
BUNDLE_DIR="${BUNDLE_DIR:-/boot/firmware/iot}"
SSH_DIR="${SSH_DIR:-/etc/ssh}"
HOSTS_FILE="${HOSTS_FILE:-/etc/hosts}"
MODULESDIR="$(OPENSSL_CONF=/dev/null openssl version -m | sed -E 's/.*"(.*)"/\1/')"
FIPS_SO="${FIPS_SO:-$MODULESDIR/fips.so}"
FIPS_CNF="$IOT_DIR/openssl-fips.cnf"          # installed in Module 3
FIPS_MODULE_CNF="$IOT_DIR/fipsmodule.cnf"     # regenerated every boot
ENROLL_PORT=8884
MQTT_PORT=8883
ID_RE='^dev-[0-9a-f]{8}$'

# ------------------------------------------------------------------ helpers
log() { echo "iot-firstboot[$PHASE]: $*"; logger -t iot-firstboot -- "[$PHASE] $*" 2>/dev/null || true; }
die() { log "ERROR: $*"; exit 1; }
trap 'die "failed at line $LINENO: $BASH_COMMAND"' ERR

# Run any command with the FIPS-only OpenSSL configuration. Every OpenSSL user
# underneath (openssl CLI, mosquitto_pub/sub via libssl) then uses the FIPS
# provider and nothing else.
fips() { OPENSSL_CONF="$FIPS_CNF" "$@"; }

systemctl_() { [[ ${IOT_TEST_MODE:-0} == 1 ]] && { log "(test mode) skip: systemctl $*"; return 0; }; systemctl "$@"; }

# ======================================================== PHASE: identity ===
phase_identity() {
  # --- 1. FIPS power-up -----------------------------------------------------
  [[ -r $FIPS_SO ]] || die "FIPS module not found at $FIPS_SO"
  [[ -r $FIPS_CNF ]] || die "missing $FIPS_CNF"
  # The module file must be byte-for-byte the one recorded when the image was built.
  echo "$(cat "$IOT_DIR/fips.so.sha256")  $FIPS_SO" | sha256sum -c --quiet - \
    || die "FIPS module file has changed since the image was built — refusing to continue"
  # fipsinstall checks the module's integrity MAC and runs its known-answer
  # self-tests (KATs); it writes the config that lets OpenSSL load the module.
  OPENSSL_CONF=/dev/null openssl fipsinstall -module "$FIPS_SO" -out "$FIPS_MODULE_CNF.new" \
    >"$IOT_DIR/fipsinstall.log" 2>&1 || die "FIPS self-tests FAILED (see $IOT_DIR/fipsinstall.log)"
  grep -q '^module *=' "$FIPS_MODULE_CNF.new" || sed -i "s#^\[fips_sect\]#[fips_sect]\nmodule = $FIPS_SO#" "$FIPS_MODULE_CNF.new"
  chmod 0644 "$FIPS_MODULE_CNF.new"; mv "$FIPS_MODULE_CNF.new" "$FIPS_MODULE_CNF"

  local provs ver want
  provs=$(fips openssl list -providers)
  ver=$(awk '/OpenSSL FIPS Provider/{f=1} f&&/version:/{print $2; exit}' <<<"$provs")
  want=$(cat "$IOT_DIR/fips.version")
  [[ $ver == "$want" ]] || die "active FIPS provider is '$ver', expected $want"
  if printf x | fips openssl md5 >/dev/null 2>&1; then die "MD5 is available — OpenSSL is NOT running FIPS-only"; fi
  log "FIPS provider $ver active; self-tests passed; non-approved algorithms refused"

  # --- 2. Device private key (created once, never leaves the device) --------
  if [[ ! -e $IOT_DIR/device.key ]]; then
    fips openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$IOT_DIR/device.key"
    chmod 0400 "$IOT_DIR/device.key"
    log "generated device private key (EC P-256) inside the FIPS module"
  fi

  # --- 3. SSH host key (created once per device) ----------------------------
  if [[ ! -e $SSH_DIR/ssh_host_ecdsa_key ]]; then
    ssh-keygen -q -t ecdsa -b 256 -N '' -C "$(hostname)" -f "$SSH_DIR/ssh_host_ecdsa_key"
    chmod 0644 "$SSH_DIR/ssh_host_ecdsa_key.pub"
    log "generated SSH host key (ECDSA P-256)"
  fi
}

# ========================================================== PHASE: enroll ===
read_conf() {   # parse KEY=VALUE without executing anything from the file
  local k v
  while IFS='=' read -r k v; do
    case $k in
      BROKER_FQDN) [[ $v =~ ^[A-Za-z0-9.-]+$ ]] && BROKER_FQDN=$v ;;
      BROKER_IP)   [[ $v =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && BROKER_IP=$v ;;
    esac
  done <"$IOT_DIR/broker.conf"
  [[ -n ${BROKER_FQDN:-} && -n ${BROKER_IP:-} ]] || die "broker.conf is missing BROKER_FQDN or BROKER_IP"
}

import_bundle() {
  # The per-device bundle (from `sudo iotctl provision`) is copied onto the
  # FAT boot partition after the image is written, so ONE golden image can
  # serve every device.
  if [[ -r $BUNDLE_DIR/device-id ]]; then
    local f
    for f in device-id enroll-token root_ca.crt ssh_user_ca.pub broker.conf; do
      [[ -r $BUNDLE_DIR/$f ]] || die "bundle is incomplete: $BUNDLE_DIR/$f missing"
    done
    for f in device-id enroll-token root_ca.crt ssh_user_ca.pub broker.conf; do
      install -m 0600 "$BUNDLE_DIR/$f" "$IOT_DIR/$f"
    done
    # Remove the bundle from the boot partition. Flash media may keep old
    # copies of blocks, which is acceptable only because the token is
    # single-use and expires.
    shred -u "$BUNDLE_DIR/enroll-token" 2>/dev/null || rm -f "$BUNDLE_DIR/enroll-token"
    rm -rf "$BUNDLE_DIR"
    log "imported provisioning bundle from the boot partition"
  fi
  [[ -r $IOT_DIR/device-id && -r $IOT_DIR/enroll-token ]] \
    || die "no provisioning bundle: copy ~/iot-bundles/<id>/* to the SD card's boot partition folder 'iot/'"
}

set_identity_names() {
  # Every clone of the golden image starts as "raspberrypi"; give this one
  # its own name, and teach it where the management server is.
  local tmp; tmp=$(mktemp)
  grep -v -e " $BROKER_FQDN\$" -e '^127\.0\.1\.1[[:space:]]' "$HOSTS_FILE" >"$tmp" || true
  echo "127.0.1.1 $DEVICE_ID" >>"$tmp"
  echo "$BROKER_IP $BROKER_FQDN" >>"$tmp"
  cat "$tmp" >"$HOSTS_FILE"; rm -f "$tmp"
  if [[ ${IOT_TEST_MODE:-0} != 1 ]]; then hostnamectl set-hostname "$DEVICE_ID"; fi
}

wait_for_time() {
  [[ ${IOT_SKIP_TIMESYNC:-0} == 1 ]] && { log "(test mode) skipping time sync"; return 0; }
  # The Pi has no battery-backed clock. Certificates and the enrollment
  # timestamp are useless with a wrong clock, so sync to the management server.
  install -d -m 0755 /etc/systemd/timesyncd.conf.d
  printf '[Time]\nNTP=%s\n' "$BROKER_IP" >/etc/systemd/timesyncd.conf.d/iot.conf
  chmod 0644 /etc/systemd/timesyncd.conf.d/iot.conf
  systemctl restart systemd-timesyncd
  local i
  for (( i = 0; i < 120; i++ )); do
    [[ $(timedatectl show -p NTPSynchronized --value 2>/dev/null) == yes ]] && { log "clock synchronized: $(date -u +%FT%TZ)"; return 0; }
    sleep 5
  done
  die "clock did not synchronize with $BROKER_IP within 10 minutes"
}

# Publish the request and wait (up to 2 minutes) for an answer. Returns 0 and
# leaves the issued response in $RESP when certificates arrive.
try_enroll_once() {
  local ts csr ssh_pub mac req subpid
  ts=$(date +%s)
  csr=$(cat "$IOT_DIR/device.csr")
  ssh_pub=$(cat "$SSH_DIR/ssh_host_ecdsa_key.pub")

  # Proof of the token: HMAC-SHA-256 over a canonical message. The token is
  # the HMAC key; it is never sent anywhere.
  mac=$(printf 'iot-enroll-v1\n%s\n%s\n%s\n%s' "$DEVICE_ID" "$ts" "$csr" "$ssh_pub" \
        | fips openssl mac -digest SHA256 -macopt "hexkey:$TOKEN" HMAC | tr 'A-F' 'a-f')
  req=$(jq -cn --arg id "$DEVICE_ID" --argjson ts "$ts" --arg csr "$csr" \
               --arg ssh "$ssh_pub" --arg mac "$mac" \
        '{v:1, device_id:$id, ts:$ts, csr:$csr, ssh_host_pub:$ssh, mac:$mac}')

  : >"$RESP_STREAM"
  # Subscribe FIRST (a retained, already-issued answer arrives immediately).
  fips mosquitto_sub -h "$BROKER_FQDN" -p "$ENROLL_PORT" --cafile "$IOT_DIR/root_ca.crt" \
       -i "enroll-$DEVICE_ID-sub" -t "enroll/$DEVICE_ID/cert" -q 1 -W 120 >"$RESP_STREAM" 2>/dev/null &
  subpid=$!
  sleep 2
  fips mosquitto_pub -h "$BROKER_FQDN" -p "$ENROLL_PORT" --cafile "$IOT_DIR/root_ca.crt" \
       -i "enroll-$DEVICE_ID-pub" -t "enroll/$DEVICE_ID/csr" -q 1 -m "$req" \
    || { kill "$subpid" 2>/dev/null || true; log "could not reach $BROKER_FQDN:$ENROLL_PORT — will retry"; return 1; }

  local line said_pending=0
  while kill -0 "$subpid" 2>/dev/null || [[ -s $RESP_STREAM ]]; do
    while IFS= read -r line; do
      [[ -n $line ]] || continue
      case $(jq -r '.status // empty' <<<"$line" 2>/dev/null) in
        issued)  printf '%s\n' "$line" >"$RESP"; kill "$subpid" 2>/dev/null || true; return 0 ;;
        pending) (( said_pending )) || { log "request accepted — waiting for an operator to run: sudo iotctl approve $DEVICE_ID"; said_pending=1; } ;;
      esac
    done <"$RESP_STREAM"
    kill -0 "$subpid" 2>/dev/null || break
    sleep 2
  done
  return 1
}

verify_and_install() {
  local t; t=$(mktemp -d)
  jq -r '.cert'          "$RESP" >"$t/device.crt"
  jq -r '.chain'         "$RESP" >"$t/ca_chain.crt"
  jq -r '.ssh_host_cert | rtrimstr("\n")' "$RESP" >"$t/ssh_host_ecdsa_key-cert.pub"

  # Check 1: the certificate contains OUR public key.
  [[ $(fips openssl x509 -in "$t/device.crt" -noout -pubkey) == \
     $(fips openssl pkey -in "$IOT_DIR/device.key" -pubout) ]] || die "issued certificate is not for this device's key"
  # Check 2: it is for OUR name.
  [[ $(fips openssl x509 -in "$t/device.crt" -noout -subject -nameopt RFC2253) == "subject=CN=$DEVICE_ID" ]] \
    || die "issued certificate has the wrong name"
  # Check 3: it chains to the root we were given in the bundle.
  fips openssl verify -CAfile "$IOT_DIR/root_ca.crt" -untrusted "$t/ca_chain.crt" "$t/device.crt" >/dev/null \
    || die "issued certificate does not chain to the trusted root"
  # Check 4: the SSH host certificate is for OUR host key.
  local want got
  want=$(ssh-keygen -lf "$SSH_DIR/ssh_host_ecdsa_key.pub" | awk '{print $2}')
  got=$(ssh-keygen -Lf "$t/ssh_host_ecdsa_key-cert.pub" | awk '/Public key:/{print $NF}')
  [[ $want == "$got" ]] || die "SSH host certificate is not for this device's host key"

  install -m 0444 "$t/device.crt"   "$IOT_DIR/device.crt"
  install -m 0444 "$t/ca_chain.crt" "$IOT_DIR/ca_chain.crt"
  install -m 0644 "$t/ssh_host_ecdsa_key-cert.pub" "$SSH_DIR/ssh_host_ecdsa_key-cert.pub"
  rm -rf "$t"
  log "certificates verified and installed (expires $(fips openssl x509 -in "$IOT_DIR/device.crt" -noout -enddate | cut -d= -f2))"
}

lock_down_ssh() {
  # After registration SSH is reachable only from the device itself, i.e.
  # through the MQTT tunnel, and only with a short-lived certificate signed
  # by the management server's SSH user CA.
  install -d -m 0755 "$SSH_DIR/sshd_config.d"
  cat >"$SSH_DIR/sshd_config.d/10-iot.conf" <<EOF
# Written by iot-firstboot.sh after registration
ListenAddress 127.0.0.1
HostKey $SSH_DIR/ssh_host_ecdsa_key
HostCertificate $SSH_DIR/ssh_host_ecdsa_key-cert.pub
TrustedUserCAKeys $IOT_DIR/ssh_user_ca.pub
AuthorizedKeysFile none
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowUsers iotadmin
EOF
  chmod 0644 "$SSH_DIR/sshd_config.d/10-iot.conf" "$IOT_DIR/ssh_user_ca.pub"
  if [[ ${IOT_TEST_MODE:-0} != 1 ]]; then
    sshd -t || die "sshd configuration test failed"
    systemctl restart ssh
  fi
  log "SSH locked to 127.0.0.1 with certificate-only login (user iotadmin)"
}

phase_enroll() {
  [[ -e $IOT_DIR/enrolled ]] && { log "already enrolled"; return 0; }
  import_bundle
  DEVICE_ID=$(tr -d '[:space:]' <"$IOT_DIR/device-id")
  TOKEN=$(tr -d '[:space:]' <"$IOT_DIR/enroll-token")
  [[ $DEVICE_ID =~ $ID_RE ]] || die "invalid device id '$DEVICE_ID'"
  [[ $TOKEN =~ ^[0-9a-f]{64}$ ]] || die "enrollment token is malformed"
  read_conf
  log "device $DEVICE_ID registering with $BROKER_FQDN ($BROKER_IP)"
  set_identity_names
  wait_for_time

  # Certificate Signing Request: public key + name, signed with the private
  # key (proof of possession). Safe to send — contains no secret.
  fips openssl req -new -key "$IOT_DIR/device.key" -subj "/CN=$DEVICE_ID" -out "$IOT_DIR/device.csr"
  # Out-of-band check: the operator compares this with `sudo iotctl pending`.
  local fp
  fp=$(fips openssl req -in "$IOT_DIR/device.csr" -noout -pubkey | fips openssl pkey -pubin -outform DER | sha256sum | cut -c1-16)
  log "CSR key fingerprint: $fp   (operator: compare with 'sudo iotctl pending')"
  echo "$fp" >"$IOT_DIR/csr-fingerprint"; chmod 0644 "$IOT_DIR/csr-fingerprint"

  RESP=$(mktemp); RESP_STREAM=$(mktemp)
  until try_enroll_once; do sleep 10; done
  verify_and_install
  lock_down_ssh

  # The token has done its job: destroy it.
  shred -u "$IOT_DIR/enroll-token" 2>/dev/null || rm -f "$IOT_DIR/enroll-token"
  rm -f "$RESP" "$RESP_STREAM"

  # Prove the new identity works: mutual TLS on the operations port.
  fips mosquitto_pub -h "$BROKER_FQDN" -p "$MQTT_PORT" --cafile "$IOT_DIR/root_ca.crt" \
       --cert "$IOT_DIR/device.crt" --key "$IOT_DIR/device.key" -i "$DEVICE_ID" \
       -t "devices/$DEVICE_ID/status" -q 1 -r \
       -m "{\"state\":\"enrolled\",\"ts\":$(date +%s)}" \
    || die "mutual-TLS test on port $MQTT_PORT failed"
  date -u +%FT%TZ >"$IOT_DIR/enrolled"
  log "REGISTRATION COMPLETE — mutual TLS on port $MQTT_PORT works"
  systemctl_ disable iot-enroll.service
}

case "$PHASE" in
  identity) [[ -d $IOT_DIR ]] || die "$IOT_DIR missing"; phase_identity ;;
  enroll)   phase_enroll ;;
  *) echo "usage: $0 identity|enroll" >&2; exit 2 ;;
esac
