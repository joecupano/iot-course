# Module 4 — Answers

> **Write your own answers first.** These are model answers; the key ideas are in
> **bold**. If yours misses one, reread the lesson section mentioned.

---

## Lesson review questions

**1.** So that **no answer can arrive before it is listening**. The registrar may reply
within milliseconds, and a `pending` reply is not retained. Subscribing first also
means a **retained "issued" answer** is delivered immediately. *(Section 3, step ⑦.)*

**2.** *(Section 3, step ⑥.)*

| Covered data | Attack it prevents |
|--------------|--------------------|
| **Device ID** | Using one device's token to request a certificate for another device |
| **Timestamp** | **Replaying** a captured request later |
| **CSR** | **Swapping in the attacker's public key** so they get a certificate for a key they hold |
| **SSH host public key** | Getting the SSH host certificate issued for the **attacker's** SSH key |

**3.** Detailed errors would be an **oracle**: they tell an attacker *which* check failed
(for example "token valid, CSR wrong"), helping them improve their attempts step by step.
Silence gives them nothing; the operator still sees the reason in the station log.
*(Section 3, step ⑧.)*

**4.** Out-of-band verification is **confirming an identity through a second, independent
channel** instead of trusting the network that carried the request. In this course the
operator compares the **CSR key fingerprint shown on the Pi's console** with the one
shown by **`sudo iotctl pending`** before approving. *(Section 3, step ⑨.)*

**5.** The certificate contains **its own public key**; the subject is **its own name**
(`CN=<device-id>`); it **chains to the root CA from its bundle**; and the SSH host
certificate is for **its own SSH host key**. *(Section 3, step ⑪.)*

**6.** **Through the MQTT tunnel** (later modules), reaching `sshd` on the device's
`127.0.0.1`, logging in as **`iotadmin`** with an **8-hour SSH certificate** from the
station's SSH user CA. They cannot SSH to its IP because **`sshd` listens only on
`127.0.0.1`**, `AuthorizedKeysFile none` disables ordinary keys, and passwords are off.
*(Section 3, step ⑪.)*

**7.** **Build provider `3.1.2`** (from its hash-verified source) instead of 3.0.9, and
**write `3.1.2` to `/etc/iot/fips.version`** (recording the new `fips.so` hash as usual).
**Nothing else changes**: not the script, the units or the management station.
*(Section 6.)*

---

## Lab questions

**Q1.** Checking **before** writing proves you are about to copy **exactly the golden image
you sealed**, not a corrupted or modified file. Otherwise you would spend time writing
and booting a bad image, and a tampered one could put an attacker's code into your
fleet. (Checking after writing is also useful, to catch a bad card, but it does not
replace checking the source.)

**Q2.** **`enroll-token`** is the only secret. An attacker with it would also need to
**reach the broker on port 8884** from the network, **before the token expires** (7 days)
and **before the real device uses it**. They would still have to **get past operator
approval**: their request shows a **different key fingerprint** from the real device's
console. `root_ca.crt` and `ssh_user_ca.pub` are public; `device-id` and `broker.conf`
are not secret.

**Q3.** Because the boot partition is **FAT32**, which your computer can **open and write
without special tools** on any operating system. That lets **one golden image serve every
device**: the identity is added after cloning. *(Module 3 lesson, section 5.)*

**Q4.** It is in **`/etc/iot/device.key`** on the Pi's SD card, readable only by root (mode
`0400`). It was **generated inside the FIPS module on this Pi**, and **nobody else has ever
seen it**, not even the management station. Only the public key left the device, inside
the CSR.

**Q5.** Anyone who copied the bundle could send a request with a **valid HMAC**. The token
proves *someone has the bundle*, not *which machine* is asking. The fingerprint is
computed from the **key generated on the physical device in front of you**, so a match
proves **the request came from that device**. A request from a copied bundle would show a
different fingerprint.

**Q6.** From the **device's TLS client certificate**. On port 8883 the broker requires a
certificate, and `use_identity_as_username true` makes it use the **certificate's CN**
(`dev-xxxxxxxx`) as the username. The device proved it owns that name by completing the
TLS handshake with its private key.

**Q7.**

| Field | Meaning |
|-------|---------|
| **Subject** `CN=dev-xxxxxxxx` | Whose certificate this is: the device's identity |
| **Issuer** `O=IoT Lab, CN=IoT Intermediate CA (mgmt.iot.lan)` | Who signed it: your station's intermediate CA |
| **notBefore / notAfter** | Valid for **90 days** from issue |
| **`CA:FALSE`** | This certificate **cannot sign other certificates** |
| **TLS Web Client Authentication** | Extended key usage `clientAuth`: it can only be used **as a TLS client**, not to run a server |

**`enroll-token` is gone.** The device **shredded it after successful registration**, and
the station deleted its copy when it issued the certificate. It is a one-time secret, and
it has been used.

**Q8.** Because the module could be **tampered with or corrupted at any time after
registration** (a modified file, a failing SD card). A registered device holds a trusted
identity, which makes it the **most valuable target**. FIPS also requires **power-up
self-tests every time the module is loaded**, not just once.

---

## Experiments

**A. Replay the bundle.** Two independent defenses: **(1) the station** refuses because the
token was **burned at approval** ("no outstanding enrollment token"); **(2) the device**
refuses any certificate that is **not for its own key**, which catches the first device's
retained answer if it is still there (it is cleared after 24 hours). Either defense alone
would stop the replay.

**B. Wrong clock.** The device waits up to 10 minutes and then logs **`clock did not
synchronize with <station-ip> within 10 minutes`** and exits with an error. systemd
retries the service after 60 seconds, and once the time service is back it continues
normally. Refusing is right because with a wrong clock **certificate validity checks are
meaningless** (an expired or not-yet-valid certificate could look fine, or a good one
could look bad), and the registrar would **reject the request's timestamp** anyway. That
timestamp check is what stops replays.

**C. Revocation.** `mosquitto_pub` **fails to connect** (a TLS error and a non-zero exit
code). Revoking marked the certificate as revoked in the CA database, **regenerated the
CRL**, and **restarted the broker** so it loaded the new CRL. The broker checks the CRL
during every TLS handshake, so the device's still-unexpired certificate is refused.

**D. Reject flow.** `iotctl reject` deleted the pending request **and the token**. The
device keeps retrying, but the registrar now finds **no outstanding token** and silently
ignores it. To try again you must **provision a new token**.

---

## Final reflection

There is no single right answer. A strong explanation, in plain language:

- **Why it can be trusted:** it made its own secret key, which has never left it; the
  management station checked it and a person confirmed it was the right device before
  giving it an "ID card" (certificate); and it only talks over encrypted connections,
  showing that ID card every time.
- **If it is stolen:** the thief has the device and its key, so the admin **revokes** its
  certificate and the station refuses it from the next connection. Even without that,
  the ID card **expires in 90 days**. The thief cannot use it to get into other devices
  (each has its own key) or to log in over the network (remote login was locked down
  at registration).
- Avoids jargon, or explains every technical word it uses.
