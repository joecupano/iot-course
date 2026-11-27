#!/usr/bin/env python3
"""
registrar.py - IoT device enrollment and renewal service (runs as 'registrar').

FIPS design rule: Python never performs cryptography here. HMAC verification,
CSR validation, X.509 signing and SSH host-certificate signing all go through
the `openssl` CLI (EVP API -> OpenSSL FIPS provider). TLS to the broker uses
Python's ssl module, which is linked to the system libssl and therefore uses
the same FIPS-only OpenSSL configuration (OPENSSL_CONF).

Enrollment (topic enroll/<id>/csr, anonymous TLS on 8884):
  {"v":1, "device_id":..., "ts":<unix>, "csr":<PEM>, "ssh_host_pub":<openssh>,
   "mac":<hex HMAC-SHA-256 over the canonical message, key = one-time token>}
  canonical = "iot-enroll-v1\n<id>\n<ts>\n<csr stripped>\n<ssh pub stripped>"
  The token itself never crosses the network.

Renewal (topic devices/<id>/renew/csr, mutual TLS on 8883; the broker ACL
guarantees only the holder of <id>'s certificate can publish there):
  {"csr": <PEM>}  ->  devices/<id>/renew/cert  {"cert":..., "chain":...}
"""
import fcntl
import json
import os
import re
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import paho.mqtt.client as mqtt

sys.path.insert(0, "/usr/local/lib/iot")
import sshcert  # noqa: E402  (pure byte assembly; signing via openssl)

STATE = Path("/var/lib/iot")
CA = STATE / "ca"
INT = CA / "intermediate"
CA_CNF = CA / "openssl-intermediate.cnf"
LOCK = INT / ".lock"
REG = STATE / "registrar"
DB = STATE / "registrar-db"
SSH_HOST_CA = STATE / "ssh" / "host_ca.pem"
ID_RE = re.compile(r"^dev-[0-9a-f]{8}$")
MAX_SKEW = 600                                    # seconds
DEVICE_CERT_DAYS = int(os.environ.get("DEVICE_CERT_DAYS", "90"))
REQUIRE_APPROVAL = os.environ.get("REQUIRE_APPROVAL", "1") == "1"
SSH_HOST_CERT_VALIDITY = os.environ.get("SSH_HOST_CERT_VALIDITY", "52w")
RETAIN_SECONDS = 86400                            # retained enroll response lifetime

lock = threading.Lock()


def log(msg):
    print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "[registrar]", msg, flush=True)


def openssl(*args, data=None, check=True):
    r = subprocess.run(["openssl", *args], input=data, capture_output=True)
    if check and r.returncode != 0:
        raise ValueError(f"openssl {args[0]} failed: {r.stderr.decode(errors='replace').strip()[:300]}")
    return r


def tmpfile(content: bytes) -> str:
    fd, path = tempfile.mkstemp()
    os.write(fd, content); os.close(fd)
    return path


# ------------------------------------------------------------------ checks
def hmac_hex(token_hex: str, message: bytes) -> str:
    if not re.fullmatch(r"[0-9a-f]{64}", token_hex):
        raise ValueError("stored token malformed")
    p = tmpfile(message)
    try:
        out = openssl("mac", "-digest", "SHA256", "-macopt", f"hexkey:{token_hex}", "-in", p, "HMAC")
    finally:
        os.unlink(p)
    return out.stdout.decode().strip().lower()


def constant_time_eq(a: str, b: str) -> bool:
    # Comparison of two public-length hex strings; no cryptography involved.
    if len(a) != len(b):
        return False
    r = 0
    for x, y in zip(a.encode(), b.encode()):
        r |= x ^ y
    return r == 0


def check_csr(csr_pem: str, device_id: str) -> None:
    p = tmpfile(csr_pem.encode())
    try:
        openssl("req", "-in", p, "-noout", "-verify")            # proof of possession
        subj = openssl("req", "-in", p, "-noout", "-subject", "-nameopt", "RFC2253").stdout.decode().strip()
        if subj != f"subject=CN={device_id}":
            raise ValueError(f"CSR subject {subj!r} != CN={device_id}")
        pub = openssl("req", "-in", p, "-noout", "-pubkey").stdout
        text = openssl("pkey", "-pubin", "-noout", "-text", data=pub).stdout.decode()
        if "prime256v1" not in text and "P-256" not in text:
            raise ValueError("CSR key must be EC P-256")
    finally:
        os.unlink(p)


def device_has_valid_cert(device_id: str) -> bool:
    for line in (INT / "index.txt").read_text().splitlines():
        f = line.split("\t")
        if len(f) >= 6 and f[0] == "V" and f[5] == f"/CN={device_id}":
            return True
    return False


# ----------------------------------------------------------------- signing
def sign_device_csr(csr_pem: str) -> str:
    p = tmpfile(csr_pem.encode())
    try:
        with open(LOCK, "a") as lf:
            fcntl.flock(lf, fcntl.LOCK_EX)
            out = openssl("ca", "-config", str(CA_CNF), "-batch", "-notext",
                          "-extensions", "ext_device", "-days", str(DEVICE_CERT_DAYS), "-in", p)
    finally:
        os.unlink(p)
    return out.stdout.decode()


def sign_ssh_host_key(device_id: str, ssh_pub: str) -> str:
    r = subprocess.run([sys.executable, "/usr/local/lib/iot/sshcert.py", "sign",
                        "--ca", str(SSH_HOST_CA), "--type", "host", "--id", device_id,
                        "--principals", device_id, "--validity", SSH_HOST_CERT_VALIDITY],
                       input=ssh_pub.encode(), capture_output=True)
    if r.returncode != 0:
        raise ValueError(r.stderr.decode().strip())
    return r.stdout.decode()


def chain_pem() -> str:
    return (INT / "intermediate.crt").read_text()


# --------------------------------------------------------------- handlers
def handle_enroll(client, device_id: str, payload: bytes):
    req = json.loads(payload)
    if req.get("v") != 1 or req.get("device_id") != device_id:
        raise ValueError("version or device_id mismatch")
    tok_file = DB / "tokens" / f"{device_id}.json"
    if not tok_file.exists():
        raise ValueError("no outstanding enrollment token")
    tok = json.loads(tok_file.read_text())
    now = int(time.time())
    if now > tok["expires"]:
        raise ValueError("enrollment token expired")
    ts = int(req["ts"])
    if abs(now - ts) > MAX_SKEW:
        raise ValueError(f"timestamp skew {now - ts}s (check device clock/NTP)")
    csr, ssh_pub = req["csr"].strip(), req["ssh_host_pub"].strip()
    canonical = f"iot-enroll-v1\n{device_id}\n{ts}\n{csr}\n{ssh_pub}".encode()
    if not constant_time_eq(hmac_hex(tok["token"], canonical), str(req["mac"]).lower()):
        raise ValueError("token proof (HMAC) invalid")
    check_csr(csr, device_id)
    sshcert.parse_openssh_pub(ssh_pub)                         # ecdsa-sha2-nistp256 only

    pending = DB / "pending" / f"{device_id}.json"
    pending.write_text(json.dumps({"csr": csr, "ssh_host_pub": ssh_pub, "received": now}))
    log(f"{device_id}: valid enrollment request received")
    if REQUIRE_APPROVAL:
        client.publish(f"enroll/{device_id}/cert", json.dumps({"status": "pending"}), qos=1)
        log(f"{device_id}: awaiting operator approval (iotctl approve {device_id})")
    else:
        (DB / "approved" / device_id).touch()


def issue_approved(client):
    for marker in sorted((DB / "approved").iterdir()):
        device_id = marker.name
        try:
            if not ID_RE.match(device_id):
                raise ValueError("bad id")
            pending = DB / "pending" / f"{device_id}.json"
            tok_file = DB / "tokens" / f"{device_id}.json"
            if not pending.exists() or not tok_file.exists():
                raise ValueError("no pending request or token")
            if int(time.time()) > json.loads(tok_file.read_text())["expires"]:
                raise ValueError("token expired before approval")
            req = json.loads(pending.read_text())
            cert = sign_device_csr(req["csr"])
            host_cert = sign_ssh_host_key(device_id, req["ssh_host_pub"])
            resp = {"status": "issued", "cert": cert, "chain": chain_pem(), "ssh_host_cert": host_cert}
            # Retained so a device that reconnects while waiting still gets it;
            # cleared after RETAIN_SECONDS. Contents are public (certificates).
            client.publish(f"enroll/{device_id}/cert", json.dumps(resp), qos=1, retain=True)
            tok_file.unlink()                                  # one-time token: burn it
            (DB / "issued" / f"{device_id}.json").write_text(
                json.dumps({"issued": int(time.time()), "retained": True}))
            pending.unlink()
            log(f"{device_id}: certificate and SSH host certificate issued; token retired")
        except Exception as e:  # noqa: BLE001
            log(f"{device_id}: approval failed: {e}")
        finally:
            marker.unlink(missing_ok=True)


def clear_old_retained(client):
    now = int(time.time())
    for f in (DB / "issued").glob("*.json"):
        rec = json.loads(f.read_text())
        if rec.get("retained") and now - rec["issued"] > RETAIN_SECONDS:
            client.publish(f"enroll/{f.stem}/cert", b"", qos=1, retain=True)
            rec["retained"] = False
            f.write_text(json.dumps(rec))


def handle_renew(client, device_id: str, payload: bytes):
    if not device_has_valid_cert(device_id):
        raise ValueError("no valid certificate on record (revoked or unknown)")
    csr = json.loads(payload)["csr"].strip()
    check_csr(csr, device_id)
    cert = sign_device_csr(csr)
    client.publish(f"devices/{device_id}/renew/cert",
                   json.dumps({"cert": cert, "chain": chain_pem()}), qos=1)
    log(f"{device_id}: certificate renewed")


# ------------------------------------------------------------------- MQTT
def on_connect(client, userdata, flags, reason_code, properties):
    if reason_code.is_failure:
        log(f"broker refused connection: {reason_code}")
        return
    client.subscribe([("enroll/+/csr", 1), ("devices/+/renew/csr", 1)])
    log("connected to broker; listening for enrollments and renewals")


def on_message(client, userdata, msg):
    parts = msg.topic.split("/")
    device_id = parts[1] if len(parts) > 1 else ""
    if not ID_RE.match(device_id) or len(msg.payload) > 32768:
        log(f"ignored message on {msg.topic!r}")
        return
    try:
        with lock:
            if parts[0] == "enroll":
                handle_enroll(client, device_id, msg.payload)
            elif parts[0] == "devices":
                handle_renew(client, device_id, msg.payload)
    except Exception as e:  # noqa: BLE001
        # No error detail is returned to the sender (no oracle); log only.
        log(f"{device_id}: rejected {parts[0]} request: {e}")


def main():
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_verify_locations(cafile=str(STATE / "public" / "root_ca.crt"))
    ctx.load_cert_chain(certfile=str(REG / "registrar.crt"), keyfile=str(REG / "registrar.key"))

    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id="registrar")
    client.tls_set_context(ctx)
    client.on_connect = on_connect
    client.on_message = on_message
    client.reconnect_delay_set(1, 30)
    client.connect("127.0.0.1", 8885, keepalive=60)
    client.loop_start()
    log(f"registrar started (approval {'required' if REQUIRE_APPROVAL else 'automatic'})")
    while True:
        time.sleep(2)
        with lock:
            issue_approved(client)
            clear_old_retained(client)


if __name__ == "__main__":
    main()
