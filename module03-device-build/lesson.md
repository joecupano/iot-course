# Module 3 Lesson — Building the IoT Device on a Raspberry Pi 4

> **Goal for this module:** understand what goes onto the device, what the FIPS module
> does (and does not) protect on a Pi, how the device behaves at every boot, and how
> one "golden image" can produce many devices that each have their own identity.

---

## 1. The hardware: Raspberry Pi 4

| Feature | Pi 4 (this course) | Pi 5 (coming later) |
|---------|--------------------|---------------------|
| System-on-chip | Broadcom BCM2711, 4 × Cortex-A72, 64-bit | Broadcom BCM2712, 4 × Cortex-A76, 64-bit |
| ARM cryptography extensions (hardware AES/SHA) | **No**: AES and SHA run in software | **Yes**: much faster crypto |
| Signed (secure) boot | Supported | Supported |
| FIPS module in this course | OpenSSL FIPS Provider **3.0.9** (FIPS 140-2, cert #4282) | OpenSSL FIPS Provider **3.1.2** (FIPS 140-3, cert #4985) |

**Why 3.0.9 and not 3.0.8?** Both versions are on certificate #4282, but 3.0.9 fixed a
security bug (CVE-2023-1255) that affected the FIPS module **on 64-bit ARM**, which is
exactly what a Pi 4 is. Picking the patched version that is still inside the validated
set is a good habit.

### What a Pi cannot give you (be honest about limits)

- **No validated key storage.** The device key is a file on the SD card. Someone with
  the card can copy it. Real products add a secure element or TPM.
- **No validated randomness source.** FIPS expects an entropy source that has itself
  been validated; the Pi's hardware random generator has not been.
- **No battery-backed clock.** At power-on the Pi does not know the time until it
  syncs over the network. Certificates depend on the clock, so we sync first.

We are learning the *process*. The process is the same on certified hardware.

---

## 2. The software stack on the device

```mermaid
flowchart TB
  subgraph OS["Raspberry Pi OS Lite (64-bit)"]
    subgraph AGENT["IoT agent (runs with OPENSSL_CONF=/etc/iot/openssl-fips.cnf)"]
      FB["iot-firstboot.sh<br/>identity (every boot) and<br/>enroll (until registered)"]
      CLI["openssl CLI<br/>key generation, CSR, HMAC,<br/>certificate checks"]
      MQ["mosquitto_pub / mosquitto_sub<br/>MQTT over TLS"]
      JQ["jq<br/>builds and reads JSON messages"]
    end
    subgraph LIB["OpenSSL 3 library (from the OS)"]
      FIPS[["fips.so 3.0.9<br/>the FIPS MODULE"]]
    end
    AGENT -->|every crypto call| LIB
    LIB ~~~ UNITS["systemd units:<br/>iot-identity.service, iot-enroll.service"]
    LIB ~~~ SSHD["sshd<br/>(locked to 127.0.0.1 after registration)"]
    LIB ~~~ NFT["nftables firewall"]
  end
```

### Scoped FIPS: only the IoT agent

We do **not** switch the whole operating system to FIPS-only. Instead, the IoT agent's
commands run with a special configuration file:

```
OPENSSL_CONF=/etc/iot/openssl-fips.cnf openssl ...
```

That file activates only the FIPS provider. Everything else in Raspberry Pi OS (the
package manager, the desktop tools if any) keeps working normally. This is the same
pattern the management container uses.

### What is inside the FIPS boundary on the device, and what is not

| Inside (done by the FIPS module) | Outside (and why) |
|----------------------------------|-------------------|
| Device private key generation (EC P-256) | **OpenSSH**: it uses its own code paths, not the provider (same reason as on the server) |
| CSR signing | Disk storage: the Pi 4's SD card is not encrypted in this course |
| HMAC proof of the enrollment token | The Linux kernel's random number generator (entropy source) |
| All MQTT TLS connections (enrollment and operation) | Everything not started with the FIPS config |
| Certificate verification | |

> **Exam tip:** "We use FIPS" is never the whole answer. A professional states the
> **boundary**: which operations go through the validated module and which do not.

---

## 3. Getting the FIPS module onto the Pi

The Security Policy says the module must be **built from the validated source** in a
specific way. On the Pi we do exactly what the container does:

```bash
curl -fsSLO https://github.com/openssl/openssl/releases/download/openssl-3.0.9/openssl-3.0.9.tar.gz
echo "eb1ab04781474360f77c318ab89d8c5a03abc38e63d65a603cabbf1b00a1dc90  openssl-3.0.9.tar.gz" | sha256sum -c -
tar xzf openssl-3.0.9.tar.gz && cd openssl-3.0.9
./Configure enable-fips && make -j4        # about 20–30 minutes on a Pi 4
```

Then we install **only** `providers/fips.so` into the OS's OpenSSL modules folder and
record two facts in `/etc/iot/`:

| File | Contents | Used for |
|------|----------|----------|
| `fips.so.sha256` | SHA-256 of the installed `fips.so` | Detecting any change to the module file |
| `fips.version` | `3.0.9` | Detecting a wrong module (for example, a downgrade) |

---

## 4. Two services, two phases

```mermaid
flowchart LR
  ON(["power on"]) --> ID
  subgraph ID["iot-identity.service (EVERY boot, before sshd)"]
    direction TB
    I1["① Check fips.so hash"] --> I2["② openssl fipsinstall (self-tests)"] --> I3["③ Version = 3.0.9?"] --> I4["④ MD5 must FAIL"] --> I5["⑤ Create device.key if missing"] --> I6["⑥ Create SSH host key if missing"]
  end
  ID -->|"success<br/>(if it fails, enrollment never starts)"| EN
  subgraph EN["iot-enroll.service (only while /etc/iot/enrolled does NOT exist)"]
    direction TB
    E1["import bundle"] --> E2["set hostname / hosts"] --> E3["sync clock"] --> E4["CSR"] --> E5["HMAC proof"] --> E6["wait for approval"] --> E7["verify certificates"] --> E8["install"] --> E9["lock SSH"] --> E10["destroy token"] --> E11["test mTLS"] --> E12(["done"])
  end
```

| Unit | When it runs | Why it is separate |
|------|-------------|--------------------|
| `iot-identity.service` | Every boot, early, before `ssh.service` | The FIPS self-test must run every boot, and the SSH host key must exist before `sshd` starts |
| `iot-enroll.service` | Only until registration succeeds (`ConditionPathExists=!/etc/iot/enrolled`), retries every 60 s on failure | It may wait a long time (network, clock, operator approval) and must not block anything else |

Module 4 walks through the enroll phase line by line.

---

## 5. The golden image idea

Preparing each Pi by hand would take an hour per device. Instead we prepare **one** Pi,
then **clone** its SD card. But a clone copies *everything*, including things that must
be unique.

### What must NOT be in the golden image

| Item | Where | Why it must go |
|------|-------|----------------|
| Device private key | `/etc/iot/device.key` | Every clone would *be the same device*. One theft = all devices compromised. |
| CSR, FIPS self-test output | `/etc/iot/device.csr`, `fipsmodule.cnf`, `fipsinstall.log` | Belong to one boot of one device |
| SSH host keys | `/etc/ssh/ssh_host_*` | Clones would share a host identity; an attacker who has one can impersonate all |
| Machine ID | `/etc/machine-id` | Used by systemd and networking (DHCP) to tell machines apart |
| Enrollment token or bundle | `/etc/iot/enroll-token`, `/boot/firmware/iot/` | A secret for one specific device |
| Logs and shell history | `/var/log`, journal, `~/.bash_history` | May leak information; the image should be clean |

### What MUST be in the golden image

- Raspberry Pi OS Lite (64-bit), updated
- Packages: `mosquitto-clients`, `jq`, `nftables`
- `fips.so` (3.0.9) installed, plus `/etc/iot/fips.so.sha256` and `/etc/iot/fips.version`
- `/etc/iot/openssl-fips.cnf`
- `/usr/local/sbin/iot-firstboot.sh` and the two units, **enabled**
- The local user `iotadmin` (password locked; it can only log in with an SSH certificate)
- The firewall configuration

### The per-device bundle: identity added *after* cloning

```mermaid
flowchart LR
  G[("golden image")]
  G -->|clone| C1["SD card 1"] --> B1["copy bundle for dev-4a7c19e2<br/>into bootfs/iot/"]
  G -->|clone| C2["SD card 2"] --> B2["copy bundle for dev-9be01c33<br/>into bootfs/iot/"]
  G -->|clone| C3["SD card 3"] --> B3["copy bundle for dev-17f2aa40<br/>into bootfs/iot/"]
```

Why the **boot partition**? It is formatted **FAT32**, which every computer (Windows,
macOS, Linux) can open without special tools. When you put the SD card in your computer
it shows up as a drive called **`bootfs`**. On the Pi the same partition is mounted at
`/boot/firmware`. The first-boot script picks up `/boot/firmware/iot/`, moves it into
`/etc/iot/`, and deletes it from the boot partition.

> **Why is it OK that the token sits on a FAT partition for a little while?** Because
> the token works **once**, **expires in 7 days**, and still needs **operator approval**.
> Even an attacker who copies it races a human approver who is watching for the real device.

---

## 6. Hardening the image

| Measure | How | Why |
|---------|-----|-----|
| Inbound firewall | `nftables`: drop everything new except SSH from your home network (pre-registration) and DHCP | Fewer doors |
| SSH lock-down after registration | The script rebinds `sshd` to `127.0.0.1`, certificate-only, user `iotadmin` only | After registration, the only way in is the MQTT tunnel with an 8-hour certificate |
| Locked service account | `iotadmin` has no password | No password to guess or reuse |
| Minimal packages | Pi OS **Lite** (no desktop) | Less software means fewer vulnerabilities |

> **Home-lab note:** your own Pi user account (created with Raspberry Pi Imager when you
> installed Pi OS) stays in the image so you can log in at the console for
> troubleshooting. In production you would remove or lock interactive accounts.

---

## 7. Capturing and cloning images

| Task | Linux | macOS | Windows |
|------|-------|-------|---------|
| Find the card | `lsblk` | `diskutil list` | Disk Management |
| Read card → image | `sudo dd if=/dev/sdX of=golden.img bs=4M status=progress conv=fsync` | `sudo dd if=/dev/rdiskN of=golden.img bs=4m` | Win32 Disk Imager → **Read** |
| Write image → card | `sudo dd if=golden.img of=/dev/sdX bs=4M status=progress conv=fsync` | `sudo dd if=golden.img of=/dev/rdiskN bs=4m` | Raspberry Pi Imager → *Use custom* (choose **no** OS customization) |
| Fingerprint | `sha256sum golden.img` | `shasum -a 256 golden.img` | `certutil -hashfile golden.img SHA256` |

Rules of thumb:

- ⚠️ **`dd` overwrites whatever you point it at.** Triple-check the device name. Writing
  to your computer's own disk instead of the SD card would erase it.
- The destination card must be **at least as large** as the source card.
- Always record the image's **SHA-256** and check it before writing copies. That is
  how you know your golden image was not changed or corrupted.
- Optional: compress with `xz -T0 -k golden.img` for storage.

---

## 8. Review questions

1. Name two things a Raspberry Pi 4 lacks that a certified IoT device would normally have.
2. Why do we scope FIPS to the IoT agent instead of the whole operating system?
3. List three operations inside the FIPS boundary and two outside it.
4. Why does `iot-identity.service` run on **every** boot?
5. What would go wrong if the golden image still contained `/etc/iot/device.key`? And SSH host keys?
6. Why does the bundle go on the boot partition rather than the root filesystem?
7. Why is it acceptable for the token to sit briefly on the FAT partition?
