# Module 4 Lesson — First-Time Registration: Building Trust Step by Step

> **Goal for this module:** follow a brand-new device from power-on to "trusted member of
> the fleet", and understand exactly what `iot-firstboot.sh` and the registrar do at each
> step, *and why*.

---

## 1. The problem we are solving

A freshly cloned Raspberry Pi is a stranger. It has:

- the golden image (identical to every other clone), and
- a small bundle on its boot partition: a device ID, a **one-time token**, the
  **root CA certificate**, the **SSH user CA public key**, and the broker's name and IP.

The management station has a matching record: "token for `dev-4a7c19e2`, valid 7 days".

**Registration** turns that weak, temporary, shared secret (the token) into a strong,
long-lived, private identity (a key pair plus a certificate signed by our CA), **without
the private key or the token ever crossing the network.**

### Who trusts whom, and how

| Question | Answered by |
|----------|-------------|
| Device: "Is this *really* my management station?" | The broker's TLS certificate must chain to the **root CA from the bundle** and match the broker's name |
| Station: "Is this *really* the device I provisioned?" | Proof of the **token** (HMAC) **plus** a human **approval** |
| Station: "Does this device really hold the private key for this CSR?" | The **CSR signature** (proof of possession) |
| Device: "Is this certificate really mine?" | The device checks the public key, name, and chain of what it receives |
| Afterwards, both sides | **Mutual TLS** on port 8883 |

---

## 2. The whole story in one picture

```mermaid
sequenceDiagram
  participant D as Device (iot-firstboot.sh)
  participant B as Broker
  participant R as Registrar
  participant O as Operator
  Note over D: identity phase (every boot)<br/>① FIPS self-tests, device key, SSH host key
  Note over D: enroll phase<br/>② import bundle from /boot/firmware/iot<br/>③ set hostname, /etc/hosts entry for the broker<br/>④ sync clock to the management station (NTP)<br/>⑤ build CSR (signed with device key)<br/>⑥ HMAC(token, request)
  D->>B: ⑦ subscribe enroll/dev-X/cert<br/>(:8884 TLS, device verifies broker cert)
  D->>B: publish enroll/dev-X/csr (:8884)
  B->>R: enroll/dev-X/csr
  Note over R: ⑧ check token, time, HMAC,<br/>CSR signature, name, key type<br/>save as PENDING
  R->>B: {"status":"pending"}
  B->>D: {"status":"pending"}
  Note over O: ⑨ iotctl pending<br/>compare fingerprint
  O->>R: iotctl approve dev-X
  Note over R: ⑩ sign device cert (90 days)<br/>sign SSH host cert<br/>burn token
  R->>B: {"status":"issued", cert, chain, ssh}<br/>(retained message, 24 h)
  B->>D: {"status":"issued", cert, chain, ssh}
  Note over D: ⑪ verify: my key? my name?<br/>chains to root? my SSH key?<br/>install certs, lock SSH to 127.0.0.1,<br/>destroy token
  D->>B: ⑫ publish devices/dev-X/status "enrolled"<br/>(:8883 MUTUAL TLS)
  B->>O: operator sees it
  Note over D: write /etc/iot/enrolled<br/>disable iot-enroll.service
```

The rest of this lesson explains each numbered step.

---

## 3. Step by step

### ① Identity phase: FIPS power-up, device key, SSH host key *(every boot)*

```bash
openssl fipsinstall -module "$FIPS_SO" -out /etc/iot/fipsmodule.cnf   # self-tests
fips openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out /etc/iot/device.key
```

- `fips` is a tiny helper: `OPENSSL_CONF=/etc/iot/openssl-fips.cnf "$@"`. Every crypto
  command in the script runs through it.
- The key is created **on the device**, by the **FIPS module**, and saved with mode
  `0400` (only root can read it). It never leaves the device.
- If the module was tampered with or a self-test fails, the script stops, and because
  `iot-enroll.service` *requires* `iot-identity.service`, registration never starts.

### ② Import the bundle

The script copies the five bundle files from `/boot/firmware/iot/` to `/etc/iot/`
(mode `0600`), shreds the token on the boot partition, and deletes the folder. It
validates what it reads:

- the device ID must match `dev-` followed by 8 hex characters;
- the token must be exactly 64 hex characters (256 bits);
- `broker.conf` is **parsed**, not executed (`source`-ing a file from a FAT partition
  would let anyone who edits it run commands as root).

### ③ Names

```
127.0.1.1     dev-4a7c19e2          ← the clone gets its own hostname
192.168.1.50  mgmt.iot.lan          ← how to find the broker without DNS
```

The broker's **name** matters because TLS checks that the certificate was issued for the
name you connected to. Connecting by IP alone would skip an important check.

### ④ Sync the clock

The Pi has no battery-backed clock. The script points `systemd-timesyncd` at the
management station and waits (up to 10 minutes) for synchronization. Without the
correct time:

- the broker's certificate could look "not yet valid" or "expired", and
- the registrar rejects requests whose timestamp is more than **10 minutes** off
  (that is how it stops replayed requests).

### ⑤ Build the CSR

```bash
fips openssl req -new -key /etc/iot/device.key -subj "/CN=dev-4a7c19e2" -out /etc/iot/device.csr
```

The CSR contains the **public** key and the name, signed with the **private** key. That
signature is *proof of possession*: whoever made the CSR really holds the private key.

### ⑥ Prove the token without revealing it (HMAC)

```bash
printf 'iot-enroll-v1\n%s\n%s\n%s\n%s' "$DEVICE_ID" "$ts" "$csr" "$ssh_pub" \
  | fips openssl mac -digest SHA256 -macopt "hexkey:$TOKEN" HMAC
```

HMAC-SHA-256 mixes the token (as a secret key) with the request. Anyone can *see* the
result, but only someone who knows the token can *produce* it, and changing **any** part
of the request (ID, time, CSR, SSH key) changes the result completely.

| Property | Why it matters |
|----------|----------------|
| Token never sent | An eavesdropper learns nothing reusable |
| Covers the CSR | An attacker cannot swap in *their* public key |
| Covers the timestamp | An old captured request cannot be replayed later |
| Covers the SSH host key | The SSH host certificate goes to the right key |

The request is then built safely with `jq` (no hand-made JSON quoting bugs):

```json
{"v":1,"device_id":"dev-4a7c19e2","ts":1764229437,"csr":"-----BEGIN CERTIFICATE REQUEST-----…",
 "ssh_host_pub":"ecdsa-sha2-nistp256 AAAA…","mac":"9c2c43…"}
```

### ⑦ Talk to the broker on port 8884 (TLS)

```bash
fips mosquitto_sub -h "$BROKER_FQDN" -p 8884 --cafile /etc/iot/root_ca.crt -t "enroll/$ID/cert" …  &
fips mosquitto_pub -h "$BROKER_FQDN" -p 8884 --cafile /etc/iot/root_ca.crt -t "enroll/$ID/csr" -m "$req"
```

- `--cafile root_ca.crt`: the device trusts **only** our root. A fake broker with any
  other certificate (even a "real" public one) is rejected.
- **Subscribe before publishing**, so the answer cannot arrive before we are listening.
- The ACL on port 8884 lets anyone *write* `enroll/+/csr` and *read* `enroll/+/cert`.
  Only the registrar can *write* answers.

### ⑧ The registrar checks everything

| # | Check | Stops… |
|---|-------|--------|
| 1 | The topic's device ID equals the ID in the request | Mixing up devices |
| 2 | An unexpired token exists for this ID | Unknown or old devices |
| 3 | Timestamp within ±10 minutes | Replayed requests |
| 4 | HMAC matches, compared in constant time | Anyone without the token; tampered requests |
| 5 | CSR signature is valid | Requests for keys the sender does not hold |
| 6 | CSR subject is exactly `CN=<device-id>` | Requesting a certificate for another name |
| 7 | CSR key is EC P-256 | Weak or non-approved keys |
| 8 | SSH host key is `ecdsa-sha2-nistp256` | Non-approved SSH key types |

All of these checks run through the **FIPS 140-3 module** inside the container. If any
check fails, the registrar **logs the reason and sends nothing back**. A silent failure
gives an attacker no hints (no "oracle").

If everything passes, the request is saved as **pending**, and the device gets
`{"status":"pending"}` and waits.

### ⑨ A human approves

```bash
sudo iotctl pending
dev-4a7c19e2   received 2026-11-27T08:23:45Z  CSR key fe7edeb8552036f8
```

The last column is a **fingerprint of the device's public key**. The operator compares it
with the fingerprint shown on the device's console. If they match, the request came from
the device in front of them, not from someone who copied the bundle. Then:

```bash
sudo iotctl approve dev-4a7c19e2
```

This is called **out-of-band verification**: confirming identity through a second,
independent channel (your eyes and the console) rather than the network.

### ⑩ Issue the certificates, burn the token

The registrar signs:

- the **device certificate** (`CN=dev-4a7c19e2`, `clientAuth`, `CA:FALSE`, 90 days), and
- the **SSH host certificate** for the device's ECDSA host key (principal `dev-4a7c19e2`).

It publishes them as a **retained** message (so a device that reconnects still gets
them; the message is cleared after 24 hours), then **deletes the token**. The token can
never be used again.

### ⑪ The device verifies before it trusts

The device does not blindly install what it receives:

| Check | Command (simplified) |
|-------|----------------------|
| It is *my* public key | compare `openssl x509 -pubkey` with `openssl pkey -pubout -in device.key` |
| It is *my* name | subject must be `CN=dev-4a7c19e2` |
| It chains to *my* root | `openssl verify -CAfile root_ca.crt -untrusted ca_chain.crt device.crt` |
| The SSH host cert is for *my* host key | compare fingerprints from `ssh-keygen -l` and `ssh-keygen -L` |

Then it installs the files, **locks SSH down**, and **destroys its copy of the token**:

```
ListenAddress 127.0.0.1
HostCertificate /etc/ssh/ssh_host_ecdsa_key-cert.pub
TrustedUserCAKeys /etc/iot/ssh_user_ca.pub
AuthorizedKeysFile none
PasswordAuthentication no
AllowUsers iotadmin
```

From now on, SSH is reachable only from the device itself (through the future MQTT
tunnel), only as `iotadmin`, and only with a certificate from the management station's
SSH user CA.

### ⑫ Prove it works: mutual TLS on port 8883

```bash
fips mosquitto_pub -p 8883 --cafile root_ca.crt --cert device.crt --key device.key \
  -t "devices/dev-4a7c19e2/status" -r -m '{"state":"enrolled",…}'
```

The broker reads the certificate's name (`dev-4a7c19e2`), uses it as the username, and
the ACL allows writing **only** `devices/dev-4a7c19e2/status`. The operator, subscribed
on port 8885, sees the message arrive. The script writes `/etc/iot/enrolled` and
disables `iot-enroll.service`. Registration is complete.

---

## 4. Attack scenarios: does the design hold?

| Attacker does this | What happens |
|--------------------|--------------|
| Sniffs the network during registration | Sees only TLS-encrypted traffic. Even the HMAC reveals nothing reusable. |
| Runs a fake broker | The device rejects its certificate (it does not chain to our root, or the name does not match). |
| Copies the bundle, enrolls their own Pi first | Their request shows a different key fingerprint; the operator **rejects** it (`iotctl reject` also destroys the token). |
| Replays a captured request an hour later | Timestamp is too old, and the token is already burned. |
| Edits the request to use their own CSR | HMAC no longer matches; silently ignored. |
| Uses the same bundle on a second card | The station refuses ("no outstanding enrollment token"). The second card may still receive the first device's retained answer, but rejects it ("issued certificate is not for this device's key"). Two independent defenses. |
| Publishes a fake "issued" answer on port 8884 | The ACL forbids anonymous writes to `enroll/+/cert`. Even if it got through, the device's checks in ⑪ would reject a certificate for the wrong key. |
| Steals the device later | Admin runs `iotctl revoke`; the CRL blocks it at the next connection. |

---

## 5. The device after registration

| File | What it is | Secret? |
|------|------------|---------|
| `/etc/iot/device.key` | Device private key | **YES**, never leaves the device |
| `/etc/iot/device.crt` | Device certificate (90 days) | No |
| `/etc/iot/ca_chain.crt`, `root_ca.crt` | CA certificates | No |
| `/etc/iot/ssh_user_ca.pub` | Who may sign admin SSH certificates | No |
| `/etc/ssh/ssh_host_ecdsa_key-cert.pub` | Proof of the device's SSH identity | No |
| `/etc/iot/enrolled` | Marker: registration done | No |
| ~~`/etc/iot/enroll-token`~~ | **Destroyed** | — |
| ~~`/boot/firmware/iot/`~~ | **Removed** | — |

On every later boot, `iot-identity.service` re-runs the FIPS self-tests; the enroll
service is skipped because `/etc/iot/enrolled` exists.

---

## 6. FIPS across the whole flow

| Party | Module | Standard |
|-------|--------|----------|
| Raspberry Pi 4 | OpenSSL FIPS Provider 3.0.9 | FIPS 140-2 (historical; used here for learning) |
| Management container | OpenSSL FIPS Provider 3.1.2 | FIPS 140-3 |
| Raspberry Pi 5 (future) | OpenSSL FIPS Provider 3.1.2 | FIPS 140-3 |

The two sides agree on algorithms both modules approve: **TLS 1.3 with AES-GCM**,
**ECDHE on P-256**, **ECDSA P-256 with SHA-256** signatures.

**Upgrading devices to FIPS 140-3 (Pi 5)** uses the *same* script and the *same*
management station. In Module 3, build `openssl-3.1.2` instead of `3.0.9` (hash
`a0ce69b8b97ea6a35b96875235aa453b966ba3cba8af2de23657d8b6767d6539`) and write `3.1.2`
into `/etc/iot/fips.version`. Nothing else changes.

---

## 7. Troubleshooting map

Follow the device log with `journalctl -fu iot-enroll` and the station log with
`sudo journalctl -fu iot-mgmt`.

| Device log says | Look at |
|-----------------|---------|
| `no provisioning bundle` | Are the five files in `bootfs/iot/` (folder name exactly `iot`)? |
| `clock did not synchronize` | Is chrony serving the IoT network? Is UDP 123 allowed through the station firewall? `CHRONY_LOCAL_FALLBACK=1`? |
| `could not reach …:8884` | Network, station firewall (`IOT_NET`), broker IP in `broker.conf` |
| Stuck after `request accepted — waiting…` | Nobody approved yet: `sudo iotctl pending` |
| No "accepted" message, and the station log says `rejected enroll request: …` | Read the reason: token expired, timestamp skew, or HMAC invalid (wrong or old bundle?) |
| `issued certificate is not for this device's key` | Someone else's answer, or a stale retained message; investigate! |
| `mutual-TLS test on port 8883 failed` | Station firewall for 8883; revoked certificate; clock |

---

## 8. Review questions

1. Why does the device subscribe *before* it publishes its request?
2. Which four pieces of data does the HMAC cover, and what attack does each one prevent?
3. Why does the registrar give no error message back to a device whose request fails?
4. What is out-of-band verification, and how do we do it in this course?
5. List the four checks the device performs on what it receives.
6. After registration, how would an admin reach the device's shell? Why can't they just SSH to its IP?
7. What exactly changes to move a device from FIPS 140-2 to FIPS 140-3?
