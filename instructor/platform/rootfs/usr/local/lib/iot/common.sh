# shellcheck shell=bash
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
# Shared paths and helpers for the IoT management container.
# Sourced by iot-entrypoint and iotctl.

STATE=/var/lib/iot                 # host-trusted volume: keys, CA DB, tokens
EXPORT=/var/lib/iot-export         # host-trusted volume: bundles for admins
CA=$STATE/ca
INT=$CA/intermediate
CA_CNF=$CA/openssl-intermediate.cnf
LOCK=$INT/.lock
BROKER=$STATE/broker
REG=$STATE/registrar
SSHCA=$STATE/ssh
DB=$STATE/registrar-db             # tokens/ pending/ approved/ issued/
PUBLIC=$STATE/public
ID_RE='^dev-[0-9a-f]{8}$'

BROKER_FQDN="${BROKER_FQDN:?BROKER_FQDN must be set}"
BROKER_IP="${BROKER_IP:?BROKER_IP must be set (host IoT-side IP)}"
DEVICE_CERT_DAYS="${DEVICE_CERT_DAYS:-90}"
OPERATOR_CERT_DAYS="${OPERATOR_CERT_DAYS:-30}"
TOKEN_TTL_DAYS="${TOKEN_TTL_DAYS:-7}"
CRL_DAYS="${CRL_DAYS:-30}"
export OPENSSL_CONF=/etc/ssl/openssl-fips.cnf

ts()   { date -u +%Y-%m-%dT%H:%M:%SZ; }
log()  { echo "$(ts) [iot] $*"; }
die()  { echo "$(ts) [iot] ERROR: $*" >&2; exit 1; }

# Run a command as the 'registrar' user (owner of the intermediate CA).
as_reg() { setpriv --reuid=registrar --regid=registrar --init-groups -- "$@"; }

# Sign a CSR with the intermediate CA. Cert PEM -> stdout.
ca_sign() {   # <extension-section> <days> <csr-file>
  local t rc=0; t=$(mktemp -d); chmod 0755 "$t"
  install -m 0644 "$3" "$t/req.csr"
  flock "$LOCK" setpriv --reuid=registrar --regid=registrar --init-groups -- \
    openssl ca -config "$CA_CNF" -batch -notext -extensions "$1" -days "$2" \
    -in "$t/req.csr" 2>"$t/err" || rc=$?
  (( rc == 0 )) || cat "$t/err" >&2
  rm -rf "$t"; return "$rc"
}

gen_crl() {
  local tmp; tmp=$(mktemp)
  flock "$LOCK" setpriv --reuid=registrar --regid=registrar --init-groups -- \
    openssl ca -config "$CA_CNF" -gencrl 2>/dev/null >"$tmp"
  openssl crl -in "$tmp" -noout -CAfile "$CA/ca_chain.crt" 2>&1 | grep -q 'verify OK' \
    || { rm -f "$tmp"; die "generated CRL failed verification"; }
  install -m 0644 -o root -g mosquitto "$tmp" "$CA/devices.crl"; rm -f "$tmp"
  log "CRL regenerated; next update $(openssl crl -in "$CA/devices.crl" -noout -nextupdate | cut -d= -f2)"
}

# Mosquitto checks the CRL only at TLS handshake and loads it at start-up, so a
# restart is used after revocation (the supervisor restarts it within 1s).
restart_broker() { pkill -x mosquitto || true; }
reload_broker()  { pkill -HUP -x mosquitto || true; }   # ACL changes

issue_broker_cert() {
  local csr crt
  csr=$(mktemp); crt=$(mktemp)
  openssl req -new -key "$BROKER/broker.key" -subj "/CN=$BROKER_FQDN" >"$csr"
  ca_sign ext_server 397 "$csr" >"$crt"
  cat "$crt" "$INT/intermediate.crt" >"$BROKER/broker_fullchain.pem.new"
  chown root:mosquitto "$BROKER/broker_fullchain.pem.new"; chmod 0640 "$BROKER/broker_fullchain.pem.new"
  mv "$BROKER/broker_fullchain.pem.new" "$BROKER/broker_fullchain.pem"
  rm -f "$csr" "$crt"
  log "broker certificate issued for $BROKER_FQDN / $BROKER_IP (397 days)"
}

issue_registrar_cert() {
  local csr crt
  csr=$(mktemp); crt=$(mktemp)
  as_reg openssl req -new -key "$REG/registrar.key" -subj "/CN=registrar" >"$csr"
  ca_sign ext_client 365 "$csr" >"$crt"
  install -m 0444 -o registrar -g registrar "$crt" "$REG/registrar.crt"
  rm -f "$csr" "$crt"
  log "registrar client certificate issued (365 days)"
}

# Seconds until a certificate/CRL expires (negative if already expired).
cert_secs_left() { local e; e=$(openssl x509 -in "$1" -noout -enddate | cut -d= -f2); echo $(( $(date -d "$e" +%s) - $(date +%s) )); }
crl_secs_left()  { local e; e=$(openssl crl  -in "$1" -noout -nextupdate | cut -d= -f2); echo $(( $(date -d "$e" +%s) - $(date +%s) )); }
