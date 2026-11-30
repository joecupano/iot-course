# Module 2 Lesson — Inside the IoT Management Platform

> **Goal for this module:** understand every moving part of the management station, where
> its data lives, and the workflows it supports, so that when you build it in the lab
> nothing is magic.

---

## 1. The big pieces

```mermaid
flowchart TB
  subgraph HOST["MANAGEMENT STATION (Ubuntu 24.04 Server VM)"]
    SVC["sshd (admins log in here)<br/>nftables firewall<br/>chrony (time for devices)"]
    WRAP["/usr/local/sbin/iotctl<br/>the admin command (a wrapper)"]
    STATE[("/srv/iot/state<br/>PERMANENT DATA: keys, CA database, tokens<br/>(trusted host storage)")]
    EXPORT[("/srv/iot/export<br/>hand-off area: device bundles, imports")]
    subgraph CTR["iot-mgmt CONTAINER (read-only, FIPS-only OpenSSL)"]
      EP["iot-entrypoint<br/>FIPS power-up, first-start setup,<br/>starts and watches services"]
      MQ["Mosquitto<br/>MQTT broker: ports 8884, 8883, 8885"]
      REG["registrar.py<br/>checks enrollment requests,<br/>issues and renews certificates"]
      CA["openssl ca<br/>the Intermediate Certificate Authority"]
      SSH["sshcert.py<br/>the SSH Certificate Authority<br/>(signs via the FIPS module)"]
      CTL["iotctl<br/>container-side operations<br/>(called by the host wrapper)"]
      EP ~~~ REG ~~~ SSH
      MQ ~~~ CA ~~~ CTL
    end
    SVC ~~~ WRAP
    WRAP -->|podman exec| CTL
    CTR <-->|bind-mounted volumes| STATE
    CTR <-->|bind-mounted volumes| EXPORT
  end
```

### Why a dedicated VM?

The management station is a **virtual machine that does nothing else**. In your home lab
it runs on your own computer, next to your browser and everything else you use. In a
company it would run on a server alongside other workloads. Either way, those other
programs never share an operating system with our certificate authority.

- **Its own kernel.** A container uses the kernel of whatever it runs on. In a VM we can
  switch on FIPS mode for *this* machine without forcing it on the physical server.
- **A stronger wall around the keys.** The CA keys sit on the VM's own disk. Malware
  on your computer (or another workload on a company server) still has to get through
  the hypervisor, or read the VM's disk file, to reach them.
- **Its own firewall.** Our firewall rules can control the whole machine, because no
  other service depends on them.
- **Its own network cards.** A VM can have one virtual network card on the admin
  network and another on the IoT network, without extra hardware.
- **Snapshots.** You can save the whole VM before a risky step and roll back in seconds.
  (Remember that a snapshot also contains the CA keys: protect it like the VM itself.)

In this course "the host" means this VM, **not** the computer it runs on. To keep the
two apart, we call your physical computer "your computer".

### Why split host and container?

| The **host** is responsible for | The **container** is responsible for |
|-------------------------------|--------------------------------------|
| Storing permanent data (keys, database) | Running the IoT services |
| Admin logins (SSH) | All IoT cryptography, using the FIPS module only |
| Firewall, time service, audit logs | Enforcing who may do what (ACLs, approvals) |
| Starting the container at boot (systemd/Quadlet) | Self-tests every time it starts |

**Why a container at all?**

- **Repeatable:** the same `Containerfile` builds the same system every time, on any
  learner's server.
- **Sealed:** the container's root filesystem is **read-only**. Even if an attacker got
  in, they could not change its programs.
- **Swappable:** changing the FIPS module, or upgrading, means building a new image.
  The data in `/srv/iot/state` stays where it is.
- **Least privilege:** the container runs with almost all Linux "capabilities" removed.

We use **Podman** (a container engine that needs no background daemon) and **Quadlet**
(a way to describe a container as a systemd service, so it starts at boot and restarts
if it crashes).

---

## 2. Building the image: the FIPS module

The `Containerfile` has **two stages**:

```mermaid
flowchart LR
  subgraph S1["Stage 1: fips-build"]
    direction TB
    A1["download openssl-3.1.2.tar.gz"] --> A2["verify SHA-256 = published value"] --> A3["./Configure enable-fips, then make<br/>(exactly per the Security Policy)"]
  end
  subgraph S2["Stage 2: runtime (what actually runs)"]
    direction TB
    B1["Ubuntu 24.04 + mosquitto + python3"] ~~~ B2["copy ONLY fips.so (and its hash)"] ~~~ B3["FIPS-only openssl config"] ~~~ B4["our scripts"]
  end
  S1 -->|fips.so| S2
```

Key points:

- The module is **built from the exact validated source release**, and the download is
  checked against its published hash. Any change to that source means it is no longer
  the validated module.
- Ubuntu's normal OpenSSL library **loads** our validated `fips.so`. OpenSSL guarantees
  the FIPS provider works with any OpenSSL 3.x library.
- The OpenSSL configuration (`/etc/ssl/openssl-fips.cnf`) activates **only** the FIPS
  provider (plus a "base" provider that reads key files but does no cryptography). The
  normal "default" provider is **never loaded**, so non-approved algorithms such as MD5,
  ChaCha20 and Ed25519 simply do not exist inside the container.

### Choosing and changing the module

| Build setting | FIPS 140-3 (default) | FIPS 140-2 (option) |
|---------------|----------------------|---------------------|
| `FIPS_PROVIDER_VERSION` | `3.1.2` | `3.0.9` |
| `FIPS_CMVP_CERT` | `4985` | `4282` |
| `FIPS_STANDARD` | `140-3` | `140-2` |

Our management station uses **140-3**. When a newer 140-3 module is validated, changing
these values and re-running the setup script is the entire upgrade.

---

## 3. Start-up: "power-up self-tests"

Every time the container starts, `iot-entrypoint` does this **before anything else**:

1. Checks that `fips.so` is byte-for-byte the file recorded at build time (SHA-256).
2. Runs `openssl fipsinstall`, which makes the module verify its own integrity code and
   run its **known-answer tests** (it encrypts, hashes, and signs fixed data and checks
   for the expected answers).
3. Confirms the active provider version equals the pinned version.
4. Confirms the default provider is **not** loaded.
5. Tries MD5. It must **fail**.

If any check fails, the container **refuses to start**. That is "failing closed". The
log line you will look for in the lab:

```
FIPS: OpenSSL FIPS Provider 3.1.2 active (CMVP cert 4985, FIPS 140-3); self-tests passed; non-approved algorithms refused
```

---

## 4. The trust hierarchy on the platform

```mermaid
flowchart TD
  ROOT["IoT Root CA (P-384)<br/>created and kept OFFLINE"]
  INT["IoT Intermediate CA (P-256)<br/>key in /srv/iot/state/ca/intermediate/private/"]
  ROOT -->|"signs (once, at setup)"| INT
  INT --> BRK["broker cert<br/>(serverAuth)<br/>397 days"]
  INT --> REG["registrar cert<br/>(clientAuth)<br/>365 days"]
  INT --> OP["operator certs<br/>op-#lt;admin#gt;<br/>30 days"]
  INT --> DEV["device certs<br/>dev-xxxxxxxx<br/>90 days"]
  subgraph SSHCAS["SSH Certificate Authorities"]
    SSHH["SSH Host CA (P-256)<br/>signs each device's SSH host key<br/>(proves 'this really is dev-…')"]
    SSHU["SSH User CA (P-256)<br/>signs admins' SSH keys for 8 hours<br/>(principal 'iotadmin')"]
  end
```

Each certificate gets **only** the powers it needs. A device certificate says
`clientAuth` and `CA:FALSE`: it can identify a client and cannot sign other certificates.
The CA also **ignores** anything a CSR asks for except the name. A sneaky CSR asking to
become a CA gets an ordinary device certificate.

---

## 5. Mosquitto's three doors

| Port | Bound to | Who uses it | How they authenticate | What they may do |
|------|----------|-------------|-----------------------|------------------|
| **8884** | IoT network IP | New devices, *once* | TLS (the device checks the broker); nobody is identified yet | Write `enroll/<id>/csr`, read `enroll/<id>/cert` |
| **8883** | IoT network IP | Registered devices | **Mutual TLS**: certificate CN becomes the username | Only their own topics (ACL) |
| **8885** | `127.0.0.1` only | Registrar and operators on the host | Mutual TLS | Registrar: enrollment and renewal; operators: tunnels, reading device status |

Why is it safe that port 8884 is anonymous? Because **the broker is not the gatekeeper
for enrollment; the registrar is.** Anyone can drop a letter in the mailbox, but only a
letter containing the correct token proof is answered, and even then a human must approve.

### Topic map and ACL

| Topic | Device `dev-X` may | Registrar | Operator `op-<you>` |
|-------|--------------------|-----------|---------------------|
| `enroll/dev-X/csr` | write (on 8884) | read | – |
| `enroll/dev-X/cert` | read (on 8884) | write | – |
| `devices/dev-X/status`, `…/telemetry` | write | – | read |
| `devices/dev-X/renew/csr` | write | read | read |
| `devices/dev-X/renew/cert` | read | write | read |
| `cmd/dev-X/#` | read | – | write |
| `tunnel/dev-X/…` | read `to-device`, write `from-device` | – | read and write |

The magic is `%u` in the ACL file: `pattern write devices/%u/status` means "you may
write to the status topic **whose name matches your certificate's name**". One rule
covers every device, and no device can touch another's topics.

---

## 6. Where the data lives (`/srv/iot/state` on the host)

| Path | Contents | Owner inside the container |
|------|----------|----------------------------|
| `ca/intermediate/private/intermediate.key` | Intermediate CA private key | `registrar`, mode 0400 |
| `ca/intermediate/index.txt`, `newcerts/` | Every certificate ever issued (the CA database) | `registrar` |
| `ca/devices.crl` | Certificate Revocation List | readable by the broker |
| `broker/` | Broker key and certificate, device ACL | `mosquitto` |
| `registrar/` | Registrar's own key and certificate | `registrar` |
| `registrar-db/tokens/` | One-time enrollment tokens (deleted after use) | `registrar`, 0600 |
| `registrar-db/pending/` | Requests waiting for approval | `registrar` |
| `registrar-db/issued/` | Record of completed enrollments | `registrar` |
| `ssh/host_ca.pem`, `ssh/user_ca.pem` | SSH CA private keys | 0400 |
| `public/` | Root certificate, SSH CA public keys (safe to share) | world-readable |

> **This directory is the crown jewels.** Back it up *encrypted*. Anyone who copies it
> can issue certificates your devices will trust.

---

## 7. The workflows

### Workflow A — Build and bootstrap (once)

```mermaid
sequenceDiagram
  participant A as Admin
  participant H as host-setup.sh
  participant C as Container
  A->>H: sudo ./host-setup.sh
  Note over H: checks, firewall, sshd, chrony<br/>builds image (compiles FIPS module)
  H->>C: installs Quadlet unit, starts it
  Note over C: FIPS self-tests<br/>creates intermediate key + CSR<br/>WAITING for intermediate cert
```

### Workflow B — Root ceremony (once)

```mermaid
sequenceDiagram
  participant A as Admin
  participant O as Offline machine<br/>(same image, no network)
  participant C as Container
  A->>C: sudo iotctl show-csr
  C-->>A: prints CSR
  A->>O: carry CSR on USB
  Note over O: offline-root init (root key, encrypted)<br/>offline-root sign (checks CSR, signs it)
  O-->>A: carry certs back: root_ca.crt + intermediate.crt
  A->>C: sudo iotctl import-ca
  Note over C: verifies chain<br/>issues broker and registrar certs<br/>creates CRL<br/>starts Mosquitto + registrar
```

**Always compare the CSR's SHA-256** printed by the container with the one shown by
`offline-root sign`. That out-of-band comparison is how you know nobody swapped the
CSR on the way.

### Workflow C — Provision a device

```
 sudo iotctl provision dev-4a7c19e2
   → token = 256 random bits from the FIPS DRBG, valid 7 days
   → bundle in ~/iot-bundles/dev-4a7c19e2/:
        device-id   enroll-token   root_ca.crt   ssh_user_ca.pub   broker.conf
```

The bundle goes onto the device's SD card (Module 4). The token is a **secret**: treat the
bundle like a house key.

### Workflow D — First-time registration (Module 4 in detail)

```mermaid
sequenceDiagram
  participant D as Device
  participant B as Broker
  participant R as Registrar
  participant A as Admin
  D->>B: enroll/dev-X/csr on :8884<br/>CSR + HMAC(token, request)
  B->>R: enroll/dev-X/csr
  Note over R: check token, time, HMAC,<br/>CSR signature, name, key type<br/>store as PENDING
  R->>B: enroll/dev-X/cert {"status":"pending"}
  B->>D: {"status":"pending"}
  A->>R: sudo iotctl pending
  A->>R: sudo iotctl approve dev-X
  Note over R: sign device cert (90 d)<br/>sign SSH host cert<br/>burn the token
  R->>B: enroll/dev-X/cert {"status":"issued",…}
  B->>D: {"status":"issued",…}
  Note over D: verify everything, install, lock SSH
  D->>B: devices/dev-X/status "enrolled"<br/>(mutual TLS on :8883)
```

### Workflow E — Renewal (automatic)

A registered device publishes a fresh CSR to `devices/<id>/renew/csr` over **mutual
TLS**. The ACL guarantees only the real device can publish there, so no approval is
needed. The registrar checks the device still has a valid, unrevoked certificate and
answers on `devices/<id>/renew/cert`.

### Workflow F — Revocation

```
 sudo iotctl revoke dev-4a7c19e2 keyCompromise
   → CA marks every valid certificate for that device as revoked
   → new CRL is generated and verified
   → broker restarts → the device is disconnected and can never reconnect
```

### Workflow G — Admin access

| You want to… | Command | What you get |
|--------------|---------|--------------|
| Watch or command devices over MQTT | `sudo iotctl add-operator` | `~/.iot/operator.key/.crt` (key made on the host by *you*; only the CSR enters the container) |
| SSH into a device (later modules, through the MQTT tunnel) | `sudo iotctl ssh-cert` | `~/.ssh/id_ecdsa_iot-cert.pub`, valid **8 hours** |
| Trust device SSH host certificates | `sudo iotctl known-hosts` | An `@cert-authority dev-*` line for `~/.ssh/known_hosts` |

---

## 8. Three design decisions forced by FIPS

These are great examples of how compliance shapes engineering:

1. **SSH certificates are not signed by `ssh-keygen`.** OpenSSH signs ECDSA keys with a
   low-level OpenSSL routine that bypasses the FIPS provider, and it signs Ed25519 with
   its own code. So `sshcert.py` builds the SSH certificate bytes in Python and asks
   `openssl` (running the FIPS module) to do the actual signing.
2. **No Mosquitto passwords.** Mosquitto hashes passwords with a 12-byte salt and 101
   iterations, below what the NIST rules for password hashing require. So enrollment
   proves the token with **HMAC-SHA-256**, checked by the registrar using the FIPS module.
   A bonus: the token is never sent over the network at all.
3. **No Ed25519 anywhere.** It is not available in our FIPS module, so every key is
   ECDSA P-256 (or P-384 for the root).

---

## 9. Home-lab compromises (know the difference!)

| In this course you… | In production you would… |
|---------------------|--------------------------|
| Set `ALLOW_NON_FIPS_HOST=1` (your VM runs the standard kernel, not in FIPS mode) | Run the dedicated VM in FIPS mode (FIPS kernel + crypto policy) |
| Run the VM on your everyday computer | Run it on a dedicated hypervisor in a locked server room |
| Run the "offline" root ceremony on the same VM with `--network none` | Use a truly air-gapped computer and store the root key in a safe |
| Give the VM one network card, bridged to your home network, for both admin and IoT traffic | Give the VM two virtual network cards on separate admin and IoT networks (VLANs) |
| Keep CA keys as files | Keep CA keys in a hardware security module or token |

> **Going further:** Ubuntu Pro is free for personal use on a small number of machines
> and includes Ubuntu's FIPS packages. If you want to remove the first compromise, see
> <https://ubuntu.com/pro> (do this only after you have finished the course once; it
> changes the VM's kernel).

---

## 10. Review questions

1. Why is the container's root filesystem read-only, and where does changing data go instead?
2. What five things does `iot-entrypoint` check before it will start any service?
3. Which port does a brand-new device use, and why is that port allowed to be anonymous?
4. Explain how one ACL line containing `%u` protects every device's topics.
5. Why must you compare the CSR hash during the root ceremony?
6. Why can renewals be automatic when first-time registration needs a human?
7. Name the three design decisions FIPS forced, and the reason for each.
