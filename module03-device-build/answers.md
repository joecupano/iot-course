# Module 3 — Answers

> **Write your own answers first.** These are model answers; the key ideas are in
> **bold**. If yours misses one, reread the lesson section mentioned.

---

## Lesson review questions

**1.** Any two: **validated key storage** (a secure element or TPM, so the private key
cannot simply be copied off the SD card); a **validated entropy (randomness) source**; a
**battery-backed clock**. *(Section 1.)*

**2.** Scoping keeps **the rest of Raspberry Pi OS working normally**. Package management,
OpenSSH and other tools may need algorithms the FIPS module does not offer. It also
keeps the **FIPS boundary clear and small**: we can state exactly which operations
(the IoT agent's) go through the validated module. *(Section 2.)*

**3.** Inside (any three): **device key generation, CSR signing, the HMAC token proof, all
MQTT TLS connections, certificate verification**. Outside (any two): **OpenSSH**, **the
kernel's random number generator**, **disk storage** (the SD card is not encrypted), and
anything not started with the FIPS configuration. *(Section 2.)*

**4.** So that **tampering or corruption of the module is detected at every start**, and the
device fails closed before doing any cryptography. FIPS requires **power-up self-tests**
whenever the module is loaded. It also makes sure the **SSH host key exists before
`sshd` starts**. *(Section 4.)*

**5.** With `device.key` in the image, **every clone would have the same identity**:
stealing or copying one card compromises all devices, and they could impersonate each
other. With SSH host keys in the image, **every clone would share one SSH host identity**,
so anyone holding one card could impersonate any device to an admin (man-in-the-middle).
*(Section 5.)*

**6.** The boot partition is **FAT32, readable and writable on Windows, macOS and Linux
without extra tools**, and it lets **one golden image serve every device**: identity is
added after cloning. The Linux root filesystem (ext4) is not easily writable from Windows
or macOS. *(Section 5.)*

**7.** The token **works only once**, **expires after 7 days**, and **still needs operator
approval** with a fingerprint check. An attacker who copies it races a human who is
watching for the real device. *(Section 5.)*

---

## Lab questions

**Q1.** We build and run the module for **64-bit ARM (aarch64)**: that is the platform we
compile `fips.so` for, and the reason we chose **3.0.9**. It fixes **CVE-2023-1255**, a
bug in the module's AES-XTS code **on 64-bit ARM**. A 32-bit OS would run a different
build on a different platform, and the reasoning for the version choice would not apply.

**Q2.** The Security Policy says the validated module is the one **built from the
validated source, in the documented way**. A `fips.so` downloaded from somewhere has
**unknown origin**: you cannot prove it was built from that source, unmodified, so you
cannot claim it is the validated module, and it **could be tampered with**. Building it
yourself from the hash-verified tarball keeps the chain of evidence intact.

**Q3.** With `OPENSSL_CONF=/etc/iot/openssl-fips.cnf`, OpenSSL loads **only the FIPS and base
providers**. MD5 is not in the FIPS provider, so it **fails**. Without that variable,
OpenSSL uses the OS's normal configuration, which loads the **default provider**, and
MD5 **works**. This is **scoped FIPS**: only programs started with the FIPS configuration
are restricted.

**Q4.** At the next boot `iot-identity.service` finds that **the `fips.so` hash does not
match** the recorded value (and `fipsinstall`'s integrity check would also fail), so it
**stops with an error**. Because `iot-enroll.service` requires it, **the device never
registers or talks to the station**. That is better than "keep running" because a
modified module could **silently produce weak keys or leak secrets** while everyone
believes the cryptography is validated. A device that refuses to work gets noticed; a
quietly compromised one does not. (Limitation: an attacker who can rewrite both `fips.so`
*and* `fips.so.sha256` on the card defeats this check. Secure boot and disk encryption
address that.)

**Q5.** Example rules (replace `192.168.1.50` with your station's IP):

```
chain output {
  type filter hook output priority filter; policy drop;
  oif "lo" accept
  ct state established,related accept                       # replies, e.g. to pre-registration SSH
  ip daddr 192.168.1.50 tcp dport { 8883, 8884 } accept      # MQTT: operation and enrollment
  ip daddr 192.168.1.50 udp dport 123 accept                 # NTP from the station
  udp sport 68 udp dport 67 accept                           # DHCP, or the Pi loses its address
}
```

Things to notice: **DHCP must still be allowed**. **DNS is not needed** for the station,
because the device finds it through `/etc/hosts`. But this policy also **blocks `apt`
updates and mDNS**, so you would open a maintenance path (or update through the image)
in a real deployment.

**Q6.** One sentence per item removed in Step 9:

| Item | What could go wrong |
|------|---------------------|
| Extra files in `/etc/iot` (`device.key`, CSR, `fipsmodule.cnf`, `fipsinstall.log`, …) | Every clone would share one device private key, so one stolen card compromises them all, and stale per-device files would confuse the first boot |
| SSH host keys | All clones would share an SSH host identity, so one card lets an attacker impersonate any device to an admin |
| `sshd_config.d/10-iot.conf` | A fresh clone's SSH would start locked to localhost with a host certificate that does not exist, before it has registered |
| `/boot/firmware/iot` | Every clone would carry the same device ID and one-time token, a leaked secret and a guaranteed conflict |
| `/etc/machine-id` | Clones would share a machine ID, so DHCP may give them the same IP address and logs from different devices would look like one machine |
| Build files, package cache | Wasted space on every card, and compilers and sources left on devices help an attacker |
| Logs, journal, shell history | They can reveal details of how the image was built, or something sensitive you typed, to anyone who gets a card |
