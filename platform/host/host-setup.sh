#!/usr/bin/env bash
# =============================================================================
# host-setup.sh — Prepare the trusted host and deploy the iot-mgmt container.
#
# The host must be a DEDICATED Ubuntu 24.04 VM: this script replaces the whole
# nftables ruleset and reconfigures sshd and chrony for the IoT platform only.
#
# The HOST is trusted for permanent data: all keys, the CA database and tokens
# live in /srv/iot/state (bind-mounted into the container). Administrators SSH
# into the host and use `sudo iotctl ...`, which drives the container.
#
# FIPS scope:
#   * Container: all IoT-plane cryptography (MQTT TLS, CA, HMAC, SSH CA) runs in
#     the OpenSSL FIPS Provider selected at image build.
#   * Host: must itself run in FIPS mode (FIPS kernel + FIPS crypto policy),
#     because it supplies the kernel entropy source used by the container and
#     terminates administrators' SSH. Examples:
#       RHEL 9 / derivatives : fips-mode-setup --enable && reboot
#       Ubuntu Pro           : pro enable fips-updates && reboot
#     The script refuses to run on a non-FIPS host unless ALLOW_NON_FIPS_HOST=1
#     (lab use only).
#
# Usage:  sudo ./host-setup.sh -c iot-host.conf
# =============================================================================
set -Eeuo pipefail
umask 027
trap 'echo "[x] failed at line $LINENO: $BASH_COMMAND" >&2; exit 1' ERR
log()  { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

CONFIG_FILE=""
while getopts ":c:" o; do case $o in c) CONFIG_FILE=$OPTARG;; *) die "usage: $0 -c config";; esac; done
# shellcheck disable=SC1090
[[ -n $CONFIG_FILE ]] && { [[ -r $CONFIG_FILE ]] || die "cannot read $CONFIG_FILE"; source "$CONFIG_FILE"; }

: "${BROKER_FQDN:=mgmt.iot.lan}"
: "${IOT_IF:?set IOT_IF}"
: "${ADMIN_IF:?set ADMIN_IF}"
: "${ADMIN_KEYS_DIR:=./admin-keys}"
: "${NTP_SERVERS:=time.nist.gov}"
: "${SYSLOG_HOST:=}"
: "${REQUIRE_APPROVAL:=1}"
: "${TOKEN_TTL_DAYS:=7}"
: "${DEVICE_CERT_DAYS:=90}"
: "${OPERATOR_CERT_DAYS:=30}"
: "${CRL_DAYS:=30}"
# FIPS module selection (default: FIPS 140-3, OpenSSL FIPS Provider 3.1.2, cert #4985)
: "${FIPS_PROVIDER_VERSION:=3.1.2}"
: "${FIPS_SRC_SHA256:=a0ce69b8b97ea6a35b96875235aa453b966ba3cba8af2de23657d8b6767d6539}"
: "${FIPS_CMVP_CERT:=4985}"
: "${FIPS_STANDARD:=140-3}"
: "${ALLOW_NON_FIPS_HOST:=0}"
: "${CHRONY_LOCAL_FALLBACK:=0}"   # 1 = serve local clock if no upstream NTP (lab networks)
: "${FORCE:=0}"

SRC_DIR=$(cd "$(dirname "$0")/.." && pwd)
IMAGE=localhost/iot-mgmt:fips-$FIPS_PROVIDER_VERSION

[[ $EUID -eq 0 ]] || die "run as root"
if [[ $(cat /proc/sys/crypto/fips_enabled 2>/dev/null || echo 0) != 1 ]]; then
  [[ $ALLOW_NON_FIPS_HOST == 1 ]] || die "host is not in FIPS mode (see header). ALLOW_NON_FIPS_HOST=1 for lab only."
  warn "HOST IS NOT IN FIPS MODE — acceptable for a lab, not for production"
  HOST_FIPS=0
else
  HOST_FIPS=1
fi
if [[ $FIPS_STANDARD == 140-2 ]]; then
  warn "FIPS 140-2 module selected: all 140-2 certificates are on the CMVP Historical list since 2026-09-21."
  warn "Historical modules are for EXISTING systems only; new systems need FIPS 140-3."
fi

# ----------------------------------------------------------------- network
if_cidr() { ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4}' | head -n1; }
cidr_net() { python3 -c 'import ipaddress,sys;print(ipaddress.ip_interface(sys.argv[1]).network)' "$1"; }
ic=$(if_cidr "$IOT_IF");   [[ -n $ic ]] || die "$IOT_IF has no IPv4 address"
ac=$(if_cidr "$ADMIN_IF"); [[ -n $ac ]] || die "$ADMIN_IF has no IPv4 address"
IOT_IP=${ic%/*}; ADMIN_IP=${ac%/*}
IOT_NET=${IOT_NET:-$(cidr_net "$ic")}; ADMIN_NET=${ADMIN_NET:-$(cidr_net "$ac")}

ADMIN_KEYS=()
for f in "$ADMIN_KEYS_DIR"/*.pub; do
  [[ -e $f ]] || continue
  ssh-keygen -l -f "$f" >/dev/null 2>&1 || die "invalid key $f"
  grep -q '^ssh-ed25519 ' "$f" && (( HOST_FIPS )) && die "$f is Ed25519 — not usable on a FIPS host; use: ssh-keygen -t ecdsa -b 384"
  ADMIN_KEYS+=("$f")
done
(( ${#ADMIN_KEYS[@]} )) || die "no admin keys in $ADMIN_KEYS_DIR — refusing to lock you out"
if [[ -n ${SSH_CONNECTION:-} && $(awk '{print $3}' <<<"$SSH_CONNECTION") != "$ADMIN_IP" && $FORCE != 1 ]]; then
  die "you are connected via a non-admin IP; sshd will listen only on $ADMIN_IP (FORCE=1 to override)"
fi
log "IoT side $IOT_IF $IOT_IP ($IOT_NET) | admin side $ADMIN_IF $ADMIN_IP ($ADMIN_NET)"
log "SSH will be accepted ONLY from $ADMIN_NET — make sure your workstation is inside it"

# ---------------------------------------------------------------- packages
. /etc/os-release
case "$ID ${ID_LIKE:-}" in
  *rhel*|*fedora*|*centos*)
    PKG="dnf -y install"; SSH_UNIT=sshd; SUDO_GRP=wheel
    $PKG podman nftables chrony audit openssh-server >/dev/null
    systemctl disable --now firewalld 2>/dev/null || true ;;
  *ubuntu*|*debian*)
    PKG="apt-get -y -q install --no-install-recommends"; SSH_UNIT=ssh; SUDO_GRP=sudo
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q && $PKG podman nftables chrony auditd openssh-server unattended-upgrades >/dev/null
    apt-get -y -q purge ufw >/dev/null 2>&1 || true ;;
  *) die "unsupported distribution: $ID" ;;
esac
podman --version | grep -qE ' (4\.([4-9]|[1-9][0-9])|[5-9])\.' || die "podman >= 4.4 required (Quadlet)"

# ------------------------------------------------------- state directories
log "Creating host-trusted state at /srv/iot (keys, CA DB, tokens)"
install -d -m 0700 -o root -g root /srv/iot /srv/iot/state /srv/iot/export
install -d -m 0750 -o root -g root /etc/iot-mgmt

cat >/etc/iot-mgmt/iot-mgmt.env <<EOF
BROKER_FQDN=$BROKER_FQDN
BROKER_IP=$IOT_IP
REQUIRE_APPROVAL=$REQUIRE_APPROVAL
TOKEN_TTL_DAYS=$TOKEN_TTL_DAYS
DEVICE_CERT_DAYS=$DEVICE_CERT_DAYS
OPERATOR_CERT_DAYS=$OPERATOR_CERT_DAYS
CRL_DAYS=$CRL_DAYS
EOF
chmod 0640 /etc/iot-mgmt/iot-mgmt.env

# ------------------------------------------------------------- build image
log "Building $IMAGE (FIPS $FIPS_STANDARD, CMVP #$FIPS_CMVP_CERT)"
podman build -t "$IMAGE" \
  --build-arg FIPS_PROVIDER_VERSION="$FIPS_PROVIDER_VERSION" \
  --build-arg FIPS_SRC_SHA256="$FIPS_SRC_SHA256" \
  --build-arg FIPS_CMVP_CERT="$FIPS_CMVP_CERT" \
  --build-arg FIPS_STANDARD="$FIPS_STANDARD" \
  -f "$SRC_DIR/Containerfile" "$SRC_DIR"

# ---------------------------------------------------------- quadlet unit
log "Installing Quadlet unit iot-mgmt.service"
cat >/etc/containers/systemd/iot-mgmt.container <<EOF
[Unit]
Description=IoT Management Server (FIPS $FIPS_STANDARD, OpenSSL FIPS Provider $FIPS_PROVIDER_VERSION)
Wants=network-online.target time-sync.target
After=network-online.target time-sync.target

[Container]
Image=$IMAGE
ContainerName=iot-mgmt
EnvironmentFile=/etc/iot-mgmt/iot-mgmt.env
# Host networking: Mosquitto binds $IOT_IP:8883/8884 and 127.0.0.1:8885 itself,
# so the host nftables INPUT policy governs access directly.
Network=host
Volume=/srv/iot/state:/var/lib/iot:Z
Volume=/srv/iot/export:/var/lib/iot-export:Z
ReadOnly=true
Tmpfs=/run
Tmpfs=/tmp
DropCapability=ALL
AddCapability=CHOWN DAC_OVERRIDE FOWNER SETUID SETGID KILL
NoNewPrivileges=true
HealthCmd=/usr/local/sbin/iotctl health
HealthInterval=60s
HealthStartPeriod=120s
LogDriver=journald

[Service]
Restart=always
TimeoutStartSec=900

[Install]
WantedBy=multi-user.target
EOF

# --------------------------------------------- admins, sudo, sshd hardening
log "Administrators, sudo rule and sshd"
getent group iotadmins >/dev/null || groupadd --system iotadmins
for f in "${ADMIN_KEYS[@]}"; do
  u=$(basename "$f" .pub)
  [[ $u =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "bad username from $f"
  created=0
  id "$u" >/dev/null 2>&1 || { useradd -m -s /bin/bash "$u"; passwd -l "$u" >/dev/null; created=1; }
  usermod -aG "iotadmins,$SUDO_GRP" "$u"
  home=$(getent passwd "$u" | cut -d: -f6)
  install -d -m 0700 -o "$u" -g "$u" "$home/.ssh"
  # Add the key without removing keys the account already uses.
  touch "$home/.ssh/authorized_keys"
  grep -qxF "$(cat "$f")" "$home/.ssh/authorized_keys" || cat "$f" >>"$home/.ssh/authorized_keys"
  chown "$u:$u" "$home/.ssh/authorized_keys"; chmod 0600 "$home/.ssh/authorized_keys"
  # Only NEW accounts are asked for a sudo password; existing accounts keep theirs.
  if (( created )) && [[ -t 0 ]]; then log "Set a sudo password for new admin $u (SSH stays key-only):"; passwd "$u" || true; fi
done
install -m 0755 "$SRC_DIR/host/iotctl" /usr/local/sbin/iotctl
cat >/etc/sudoers.d/iotadmins <<'EOF'
%iotadmins ALL=(root) NOPASSWD: /usr/local/sbin/iotctl
Defaults:%iotadmins log_output
EOF
chmod 0440 /etc/sudoers.d/iotadmins; visudo -cf /etc/sudoers.d/iotadmins >/dev/null

install -d /etc/ssh/sshd_config.d
cat >/etc/ssh/sshd_config.d/10-iot-admin.conf <<EOF
ListenAddress $ADMIN_IP
PermitRootLogin no
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowGroups iotadmins
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding no
PermitTunnel no
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
LogLevel VERBOSE
EOF
grep -qE '^\s*Include\s+/etc/ssh/sshd_config.d/' /etc/ssh/sshd_config \
  || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
sshd -t || die "sshd config test failed — not restarting"
if [[ $SSH_UNIT == ssh ]] && systemctl list-unit-files ssh.socket >/dev/null 2>&1; then
  systemctl disable --now ssh.socket >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/ssh.service.d/00-socket.conf /etc/systemd/system/ssh.socket.d/addresses.conf
fi
systemctl daemon-reload; systemctl enable "$SSH_UNIT" >/dev/null; systemctl restart "$SSH_UNIT"

# ------------------------------------------------------------ time service
log "chrony: serve time to $IOT_NET (device certificate checks depend on it)"
CHRONY_CONF=$( [[ -e /etc/chrony/chrony.conf ]] && echo /etc/chrony/chrony.conf || echo /etc/chrony.conf )
sed -i -E 's/^(pool|server) /#\1 /' "$CHRONY_CONF"
sed -i '/# iot-mgmt begin/,/# iot-mgmt end/d' "$CHRONY_CONF"
{ echo "# iot-mgmt begin"; for s in $NTP_SERVERS; do echo "server $s iburst"; done
  echo "allow $IOT_NET"
  [[ $CHRONY_LOCAL_FALLBACK == 1 ]] && echo "local stratum 10"
  echo "# iot-mgmt end"; } >>"$CHRONY_CONF"
systemctl enable chronyd 2>/dev/null || systemctl enable chrony >/dev/null
systemctl restart chronyd 2>/dev/null || systemctl restart chrony

# ---------------------------------------------------------------- firewall
log "nftables: SSH on admin side only; MQTT + NTP on IoT side only"
# The VM is dedicated to this platform, so we own the entire ruleset.
cat >/etc/nftables.conf <<EOF
#!/usr/sbin/nft -f
flush ruleset
table inet filter {
  chain input {
    type filter hook input priority filter; policy drop;
    iif "lo" accept
    ct state established,related accept
    ct state invalid drop
    ip protocol icmp icmp type { echo-request, destination-unreachable, time-exceeded } limit rate 10/second accept
    icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-advert, destination-unreachable, packet-too-big, time-exceeded } accept
    iifname "$ADMIN_IF" ip saddr $ADMIN_NET tcp dport 22 ct state new limit rate 10/minute accept
    iifname "$IOT_IF" ip saddr $IOT_NET ip daddr $IOT_IP tcp dport { 8883, 8884 } accept
    iifname "$IOT_IF" ip saddr $IOT_NET udp dport 123 accept
    limit rate 5/minute log prefix "nft-input-drop: " level info
  }
  chain forward { type filter hook forward priority filter; policy drop; }
  chain output  { type filter hook output priority filter; policy accept; }
}
EOF
chmod 0600 /etc/nftables.conf
nft -c -f /etc/nftables.conf || die "nftables ruleset invalid"
[[ -e /etc/sysconfig/nftables.conf ]] && echo 'include "/etc/nftables.conf"' >/etc/sysconfig/nftables.conf
systemctl enable nftables >/dev/null; systemctl restart nftables

# ----------------------------------------------------- audit, sysctl, logs
log "auditd, sysctl, logging"
install -d /etc/audit/rules.d
cat >/etc/audit/rules.d/90-iot-mgmt.rules <<'EOF'
-w /srv/iot/state/ -p wa -k iot_state
-w /srv/iot/state/ca/intermediate/private/ -p rwa -k iot_ca_key
-w /srv/iot/state/ssh/ -p rwa -k iot_ssh_ca
-w /etc/iot-mgmt/ -p wa -k iot_cfg
-w /etc/containers/systemd/ -p wa -k iot_quadlet
-w /usr/local/sbin/iotctl -p wa -k iotctl
-w /etc/ssh/sshd_config.d/ -p wa -k sshd_cfg
-w /etc/sudoers.d/ -p wa -k sudoers
-w /etc/nftables.conf -p wa -k firewall
EOF
augenrules --load >/dev/null 2>&1 || true
systemctl enable --now auditd >/dev/null 2>&1 || true
cat >/etc/sysctl.d/90-iot-hardening.conf <<'EOF'
net.ipv4.ip_forward = 0
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv4.tcp_syncookies = 1
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.unprivileged_bpf_disabled = 1
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
fs.suid_dumpable = 0
EOF
sysctl --system >/dev/null
if [[ -n $SYSLOG_HOST ]]; then
  echo "*.* @@$SYSLOG_HOST:514" >/etc/rsyslog.d/90-remote.conf; systemctl restart rsyslog || true
fi

# ------------------------------------------------------------------ start
log "Starting iot-mgmt"
systemctl daemon-reload
systemctl start iot-mgmt.service
sleep 5
journalctl -u iot-mgmt --no-pager -n 15 || true

cat <<EOF

=====================================================================
 HOST READY — container is running and waiting for the intermediate CA
=====================================================================
 1. sudo iotctl show-csr > intermediate.csr    (verify the SHA-256 in: sudo iotctl logs)
 2. Carry the image to the OFFLINE root machine:  podman save -o iot-mgmt-fips.tar $IMAGE
    There (same FIPS module), with intermediate.csr placed in ./root-ca/:
      podman load -i iot-mgmt-fips.tar
      podman run --rm -it --network none --entrypoint /usr/local/sbin/offline-root \\
        -v "\$PWD/root-ca:/root-ca:Z" $IMAGE init            # first time only
      podman run --rm -it --network none --entrypoint /usr/local/sbin/offline-root \\
        -v "\$PWD/root-ca:/root-ca:Z" $IMAGE sign /root-ca/intermediate.csr
 3. sudo iotctl import-ca root_ca.crt intermediate.crt
 4. sudo iotctl status ; sudo iotctl fips-status

 Persistent state (back up encrypted; keys inside): /srv/iot/state
 Module upgrade (e.g. new 140-3 provider): set FIPS_* in the config, re-run
 this script; state is untouched, the image is rebuilt, the unit re-pointed.
=====================================================================
EOF
