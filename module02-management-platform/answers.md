# Module 2 — Answers

> **Write your own answers first.** These are model answers; the key ideas are in
> **bold**. If yours misses one, reread the lesson section mentioned.

---

## Lesson review questions

**1.** The read-only root filesystem means **even an attacker who gets into the container
cannot change its programs or configuration**. Anything that must change goes into the
**bind-mounted volumes on the host**, `/srv/iot/state` (keys, CA database, tokens) and
`/srv/iot/export` (bundles and imports), or into small in-memory `tmpfs` areas
(`/run`, `/tmp`) that vanish on restart. *(Section 1.)*

**2.** Before starting any service, `iot-entrypoint` checks that:
(1) **`fips.so` matches the SHA-256 recorded at image build**;
(2) **`openssl fipsinstall` passes**: the module's own integrity check and known-answer self-tests;
(3) **the active provider version equals the pinned version**;
(4) **the default provider is not loaded** (and the FIPS provider is active);
(5) **MD5 fails**, proving non-approved algorithms are unavailable. *(Section 3.)*

**3.** Port **8884**. It may be anonymous because **the broker is not the gatekeeper; the
registrar is**. The ACL lets anonymous clients only write `enroll/+/csr` and read
`enroll/+/cert`, and the registrar answers only requests that carry a **valid HMAC token
proof**. Even then, a **human must approve**. *(Section 5.)*

**4.** In `pattern write devices/%u/status`, **`%u` is replaced by each client's username,
which is the CN of its certificate**. So one line means "every device may write to *its
own* status topic and nobody else's". No per-device rules are needed, and a device
cannot claim another name without that device's private key. *(Section 5.)*

**5.** Comparing the hash **out of band** proves the CSR the root signs is **exactly the CSR
the container produced**. Without it, someone who swapped the file on the way could get
the root to sign **their own key as your intermediate CA**, and every device would then
trust certificates they issue. *(Section 7, workflow B.)*

**6.** A renewal arrives over **mutual TLS** from a device that **already proved its
identity** with a valid certificate. The ACL guarantees only that device can publish on
its renewal topic, and the registrar checks the certificate is **still valid and not
revoked**. First-time registration has only a **weak, temporary token** that could have
been copied, so a human check is needed. *(Section 7, workflow E.)*

**7.** *(Section 8.)*
- **SSH certificates are signed by `sshcert.py` via `openssl`, not `ssh-keygen`**, because
  OpenSSH's ECDSA signing bypasses the FIPS provider and its Ed25519 code is its own.
- **No Mosquitto passwords; HMAC-SHA-256 token proof instead**, because Mosquitto's
  password hashing (12-byte salt, 101 iterations) does not meet NIST's password-hashing
  rules (SP 800-132). Bonus: the token never crosses the network.
- **No Ed25519 anywhere**, because it is not available in our FIPS module; keys are
  ECDSA P-256 (P-384 for the root).

---

## Lab questions

**Q0.** A matching hash proves the file is **bit-for-bit identical to the file the hash
was made from**: nothing was corrupted or changed in transit. It does **not** prove
*who* made the file. If an attacker controlled the download site, they could replace
both the ISO and `SHA256SUMS`. That is why Ubuntu also publishes a **GPG signature**
(`SHA256SUMS.gpg`) for the checksum file, and why the course pins hashes from the
official validation documents.

**Q1.** The line
`echo "${FIPS_SRC_SHA256}  openssl-${FIPS_PROVIDER_VERSION}.tar.gz" | sha256sum -c -`.
The expected hash is the published value for the validated release. If it does not
match, `sha256sum -c` exits with an error, **the `RUN` step fails and the whole image
build stops**: nothing is built from an unverified source.

**Q2.** The **`default` provider** is not listed (only `fips` and `base`). MD5 is
implemented in the default provider, **not in the FIPS provider**. With the default
provider never loaded, there is **no implementation of MD5 available**, so any request for
it fails. The image also deletes `legacy.so`.

**Q3.** The **8884** (enrollment) listener. It is safe because anonymous clients can only
**submit requests and read answers** (ACL), every request must carry a **valid HMAC proof
of a one-time token** checked by the registrar, an operator must **approve** it, and TLS
still lets the device **verify the broker's certificate**.

**Q4.** A client may **publish to `devices/<its own username>/status`**, where the
username is the CN of its certificate. `dev-4a7c19e2` may write
`devices/dev-4a7c19e2/status` and nothing similar for other devices.

**Q5.** The script reconfigures SSH to accept **only public keys from members of
`iotadmins`**, and only on the admin address. With no admin keys, **nobody could log in
afterwards**, and you would be locked out of your own server. It refuses rather than
creating that situation.

**Q6.** It lets `host-setup.sh` run on a host whose **kernel is not in FIPS mode**. In a
government deployment that is wrong because the host is part of the system. It provides
the **kernel entropy** the container's random numbers depend on, and it **terminates
administrators' SSH sessions**. Both would then use non-validated cryptography, leaving a
gap in the FIPS boundary, and new government systems are required to use validated
cryptography throughout. (Ubuntu Pro's FIPS kernel closes this gap; see the lesson,
section 9.)

**Q7.** Normally **yes**: with bridged networking your computer and the VM are on the
same home subnet (for example `192.168.1.0/24`), which is the default `ADMIN_NET`. If
your computer's address is outside the printed range, fix the networking or set
`ADMIN_NET` before closing your sessions.

**Q8.** **Substitution (man-in-the-middle) of the CSR between the server and the root.**
An attacker who swapped in their own CSR would get the root to sign *their* key as the
intermediate CA. They could then issue certificates your devices trust. The matching
hashes prove the CSR was not changed.

**Q9.** **`127.0.0.1`** (localhost). Only programs **on the management host itself** can
reach it: the registrar (the container uses host networking) and administrators who
are logged into the host. It is **not reachable from the network at all**, so the
powerful operator and registrar access never faces devices or attackers, regardless of
firewall rules.

**Q10.** **8 hours** (it starts 5 minutes in the past to tolerate small clock differences).
It is short because **a stolen certificate quickly becomes useless**, so there is no need
for an SSH revocation list. Admins must also come back to the management host, where
access is controlled and logged, to get a new one.
