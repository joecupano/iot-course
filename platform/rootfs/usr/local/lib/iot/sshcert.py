#!/usr/bin/env python3
"""
sshcert.py - OpenSSH certificate authority whose signatures are made by the
OpenSSL FIPS provider.

Why this exists: ssh-keygen (OpenSSH 9.x) signs ECDSA with the low-level
ECDSA_do_sign() API and Ed25519 with its own code. Neither path goes through
an OpenSSL provider, so neither is inside the FIPS module boundary. Here,
every cryptographic operation (signing, random nonce, random serial) is done
by the `openssl` CLI through EVP, which the container configures for
fips=yes. Python only assembles the certificate bytes (RFC 4251 wire format,
OpenSSH PROTOCOL.certkeys).

Supported: CA key ECDSA P-256 (PEM). Subject keys: ecdsa-sha2-nistp256.

Usage:
  sshcert.py pubkey --key ca.pem [--comment C]           -> OpenSSH public key line
  sshcert.py sign --ca ca.pem --type user|host --id KEYID
             --principals a,b --validity 8h|52w|SECONDS
             [--option permit-pty ...] [--pub FILE|-]    -> certificate line on stdout
"""
import argparse
import base64
import struct
import subprocess
import sys
import tempfile
import time

KEYTYPE = b"ecdsa-sha2-nistp256"
CERTTYPE = b"ecdsa-sha2-nistp256-cert-v01@openssh.com"
CURVE = b"nistp256"
USER_EXTENSIONS = ("permit-X11-forwarding", "permit-agent-forwarding",
                   "permit-port-forwarding", "permit-pty", "permit-user-rc")


def s(b: bytes) -> bytes:            # RFC 4251 string
    return struct.pack(">I", len(b)) + b


def u32(n: int) -> bytes:
    return struct.pack(">I", n)


def u64(n: int) -> bytes:
    return struct.pack(">Q", n)


def openssl(*args, data: bytes = b"") -> bytes:
    r = subprocess.run(["openssl", *args], input=data, capture_output=True)
    if r.returncode != 0:
        sys.exit(f"sshcert: openssl {' '.join(args[:2])} failed: {r.stderr.decode().strip()}")
    return r.stdout


def fips_random(n: int) -> bytes:
    return openssl("rand", str(n))   # FIPS DRBG


def ec_point_from_pem(key_pem: str) -> bytes:
    """Uncompressed P-256 point (65 bytes) from a PEM private or public key."""
    spki = openssl("pkey", "-in", key_pem, "-pubout", "-outform", "DER")
    point = spki[-65:]
    if len(spki) != 91 or point[0] != 0x04:
        sys.exit("sshcert: CA key must be an EC P-256 key")
    return point


def ecdsa_pubblob(point: bytes) -> bytes:
    return s(KEYTYPE) + s(CURVE) + s(point)


def parse_openssh_pub(line: str) -> bytes:
    parts = line.strip().split()
    if len(parts) < 2 or parts[0] != KEYTYPE.decode():
        sys.exit("sshcert: subject key must be ecdsa-sha2-nistp256 "
                 "(ssh-keygen -t ecdsa -b 256); ed25519 is not FIPS-approved here")
    blob = base64.b64decode(parts[1])
    off = 0
    fields = []
    for _ in range(3):
        (ln,) = struct.unpack(">I", blob[off:off + 4]); off += 4
        fields.append(blob[off:off + ln]); off += ln
    if fields[0] != KEYTYPE or fields[1] != CURVE or len(fields[2]) != 65 or off != len(blob):
        sys.exit("sshcert: malformed ecdsa-sha2-nistp256 public key")
    return fields[2]


def der_ecdsa_to_ssh(der: bytes) -> bytes:
    """DER SEQUENCE{INTEGER r, INTEGER s} -> SSH mpint r || mpint s.
    DER INTEGER contents are already minimal two's-complement = SSH mpint."""
    def read_len(buf, i):
        ln = buf[i]; i += 1
        if ln & 0x80:
            n = ln & 0x7F
            ln = int.from_bytes(buf[i:i + n], "big"); i += n
        return ln, i
    if der[0] != 0x30:
        sys.exit("sshcert: unexpected signature encoding")
    _, i = read_len(der, 1)
    out = b""
    for _ in range(2):
        if der[i] != 0x02:
            sys.exit("sshcert: unexpected signature encoding")
        ln, i = read_len(der, i + 1)
        out += s(der[i:i + ln]); i += ln
    return out


def parse_validity(v: str) -> int:
    units = {"s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604800}
    if v[-1] in units:
        return int(v[:-1]) * units[v[-1]]
    return int(v)


def cmd_pubkey(a):
    point = ec_point_from_pem(a.key)
    line = f"{KEYTYPE.decode()} {base64.b64encode(ecdsa_pubblob(point)).decode()}"
    print(f"{line} {a.comment}" if a.comment else line)


def cmd_sign(a):
    pub_line = sys.stdin.read() if a.pub in (None, "-") else open(a.pub).read()
    subject_point = parse_openssh_pub(pub_line)
    ca_blob = ecdsa_pubblob(ec_point_from_pem(a.ca))

    now = int(time.time())
    valid_after = now - 300                       # tolerate small clock skew
    valid_before = now + parse_validity(a.validity)
    principals = b"".join(s(p.encode()) for p in a.principals.split(",") if p)
    if a.type == "user":
        ctype = 1
        opts = a.option or ["permit-pty"]
        for o in opts:
            if o not in USER_EXTENSIONS:
                sys.exit(f"sshcert: unknown extension {o}")
        extensions = b"".join(s(o.encode()) + s(b"") for o in sorted(opts))
    else:
        ctype = 2
        extensions = b""

    body = (s(CERTTYPE) + s(fips_random(32)) + s(CURVE) + s(subject_point)
            + u64(int.from_bytes(fips_random(8), "big"))
            + u32(ctype) + s(a.id.encode()) + s(principals)
            + u64(valid_after) + u64(valid_before)
            + s(b"")              # critical options
            + s(extensions)
            + s(b"")              # reserved
            + s(ca_blob))

    with tempfile.NamedTemporaryFile() as f:
        f.write(body); f.flush()
        der_sig = openssl("dgst", "-sha256", "-sign", a.ca, "-binary", f.name)
    sig = s(KEYTYPE) + s(der_ecdsa_to_ssh(der_sig))
    cert = body + s(sig)
    print(f"{CERTTYPE.decode()} {base64.b64encode(cert).decode()} {a.id}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    pk = sub.add_parser("pubkey"); pk.add_argument("--key", required=True); pk.add_argument("--comment")
    sg = sub.add_parser("sign")
    sg.add_argument("--ca", required=True)
    sg.add_argument("--type", choices=("user", "host"), required=True)
    sg.add_argument("--id", required=True)
    sg.add_argument("--principals", required=True)
    sg.add_argument("--validity", required=True)
    sg.add_argument("--option", action="append")
    sg.add_argument("--pub")
    a = p.parse_args()
    {"pubkey": cmd_pubkey, "sign": cmd_sign}[a.cmd](a)


if __name__ == "__main__":
    main()
