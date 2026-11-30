# Module 1 — Answers

> **Write your own answers first.** These are model answers. Yours do not need the same
> words, but they should contain the same key ideas (shown in **bold**). If an idea is
> missing from yours, reread the lesson section mentioned before moving on.

The self-check quiz at the end of the lab has its own answer key in the lab.

---

## Part A — IoT and why it needs security

**1. Three OWASP IoT Top 10 items** (any three; examples):

| OWASP item | Real-world example | What defends against it in our design (lesson, section 9) |
|------------|--------------------|-----------------------------------------------------------|
| I1 Weak, guessable or hardcoded passwords | Mirai logging into cameras with factory passwords | **No passwords at all** for devices: each has its own private key and certificate; mutual TLS |
| I2 Insecure network services | Telnet left open on a router | **Firewall** drops everything except the few ports needed; SSH locked to `127.0.0.1` after registration |
| I7 Insecure data transfer and storage | Sensor sending readings in plain text | **Everything is TLS-encrypted**; only FIPS-approved ciphers |
| I8 Lack of device management | Nobody knows which devices exist or how to cut one off | The management station's **inventory** (`iotctl list`), **revocation** and **certificate expiry** |
| I9 Insecure default settings | Every device shipped with the same configuration and keys | **Golden image is sealed**: no keys inside; each device makes its own at first boot |

**2. Why Mirai succeeded.** It scanned the internet for devices with **Telnet open** and
tried a short list of **factory default usernames and passwords**. Hundreds of thousands
of devices had never had them changed, so the botnet took them over and used them for
huge denial-of-service attacks. Principles that would have stopped it: **no shared
secrets** (no identical default passwords; each device has its own key),
**least privilege / defense in depth** (no Telnet; a firewall that drops unused ports),
and **certificate-based authentication** instead of passwords.

**3. NIST IR 8259A capabilities → our system:**

| Capability | In our system |
|------------|---------------|
| Device identification | Each Pi gets a unique ID (`dev-xxxxxxxx`) and a certificate with that ID as its name |
| Device configuration | The golden image plus the per-device bundle; only authorized admins change the station (`sudo iotctl`) |
| Data protection | TLS for all traffic; private key file readable only by root; FIPS-validated cryptography |
| Logical access to interfaces | Firewall; SSH locked to localhost with 8-hour certificates; MQTT ACLs |
| Software update | Planned for later modules (OTA updates); today: rebuilding the image or container |
| Cybersecurity state awareness | Logs on the station and device, `iotctl status`/`fips-status`, devices publishing status over MQTT |

---

## Part B — Cryptography, certificates, and TLS

**4. Public vs private key (any good analogy).** For example: a **mailbox with a slot**.
The slot (public key) is open to everyone, so anyone can drop a letter in. Only the
owner's key (private key) opens the box and reads the letters. Another example: a
**signature stamp** only you own (private key) and a picture of the stamp anyone can
compare against (public key). The key ideas: the public part can be shared freely; the
private part must **never** be shared, because whoever holds it **is** you.

**5. What a CSR contains:** the **public key**, the **name** being requested (the
subject, for example `CN=dev-4a7c19e2`), optionally requested extensions, and a
**signature made with the matching private key**. It is safe to send because it contains
**no secret**: the private key is never in it. The signature proves the sender holds the
private key (*proof of possession*) without revealing it.

**6. Chain of trust diagram:**

```mermaid
flowchart TD
  ROOT["IoT Root CA — kept OFFLINE"] -->|signs| INT["IoT Intermediate CA — on the management station"]
  INT -->|signs| DEV["Device certificate dev-xxxxxxxx"]
```

The root is offline because it is the ultimate anchor of trust: **if the online server is
compromised, the root key is not**, so you can revoke the intermediate and issue a new
one without re-installing trust on every device.

**7.** In normal TLS **only the server** proves its identity. In mutual TLS **both** the
server and the client do. For 2,000 sensors it beats a password because **there is no
shared secret** to steal or reuse: each sensor's private key never leaves it and is never
sent; one compromised sensor can be **revoked individually**; and there is no password
database on the server to leak.

**8.** Advantage: a stolen or leaked certificate is **only useful for a short time**, and
mistakes "heal" automatically. Disadvantage: certificates must be **renewed often**. If
renewal breaks (clock wrong, server down), devices lose access, so renewal must be
automated and monitored.

---

## Part C — MQTT and the broker

**9. Publish/subscribe for a younger sibling (example):** "Devices don't talk to each other
directly; they send messages to a post office called the broker. Each message has an
address, called a topic. Anyone who has asked the post office for that address gets a
copy."

**10.** `devices/+/status` matches **(a)** and **(d)**. `+` matches exactly **one** level:
(b) ends in `telemetry`, and (c) is missing the middle level.

**11.** A retained message is **kept by the broker** and **delivered immediately to anyone
who subscribes later**. If the device's connection drops after it was approved but before
it received its certificate, it simply reconnects and subscribes again, and the **issued
answer is waiting** for it. Nothing needs to be re-sent or re-approved.

**12.** `use_identity_as_username true` makes the broker **use the name (CN) from the
client's certificate as its username**. No password is needed. Combined with
`pattern write devices/%u/status`, where `%u` is replaced by that username, **one rule
lets every device write only its own status topic**. The identity comes from the
certificate, which the device cannot fake without the private key.

---

## Part D — FIPS 140 and validated cryptography

**13.** A cryptographic module is the **specific set of hardware, software or firmware
that implements approved security functions inside a defined boundary**, and that was
tested as a unit. Ours is the **OpenSSL FIPS Provider, the single file `fips.so`**:
version 3.1.2 on the management station and 3.0.9 on the Pi 4.

**14.** Historical means the certificate has moved off the active list, so the module
**should not be used in new procurements / new systems**. Organizations may continue to
use it in **existing systems**, based on their own risk decision. Since 21 September 2026
this applies to all FIPS 140-2 certificates.

**15.** At the time this course was written, certificate #4985 showed a sunset date of
**10 March 2030** (always check the page, as dates can change) and an overall
**security level 1** (software module). The *Security Policy* link is on the
certificate page. You must follow it because **the validation only covers the module when
it is built, configured and used exactly as the Security Policy describes**. Deviate,
for example by changing the source or the build steps, and you are no longer using the
validated module.

**16.** In a **home learning lab there is no compliance requirement**. The goal is to
learn the process, and the 140-2 module behaves the same way. A **new government system
must use FIPS 140-3** validated modules, because Historical (140-2) modules are only for
existing systems. It would also need hardware with validated key storage and entropy.
So the devices would move to the 140-3 module (Pi 5 / provider 3.1.2) and certified
hardware.

---

## Part E — Tools preview

**17.** The Pi 4's Cortex-A72 cores (BCM2711) **do not include the ARMv8 Cryptography
Extensions**, so AES and SHA run in software (slowly). The Pi 5's Cortex-A76 cores
(BCM2712) **do have them**, giving hardware-accelerated AES and SHA and much faster
TLS. You will measure the Pi 4's AES-GCM speed in Module 3.

---

## Part F — Reflection

There is no single right answer. A strong reflection:

- names a **specific** surprise, not just "everything";
- writes a question precise enough to check (for example "Where does the intermediate CA
  key live, and who can read it?" rather than "How do certificates work?"). Module 2
  answers that one in section 6;
- for the hospital question, picks one principle **and explains a consequence** of
  compromising it. For example: "No shared secrets: if all 2,000 devices shared one key,
  stealing a single bedside sensor would let an attacker impersonate every device on
  the network."
