# Course author environment (`instructor/`)

Build scripts for the course author's **own** management server and Raspberry Pi device
image, used for lesson development and rehearsal. Learners do not need this directory,
and it is left out of the learner package. (The name `instructor/` dates from when this
was a classroom course.) The author's server and devices never share code, a PKI or a
network range with the learner-facing material.

**This directory is stand-alone.** It carries its own copy of the management platform
(`platform/`) and device files (`device/`) and shares no code with the learner tree. Copy
`instructor/` anywhere, alone, and it works. Change the copies here freely while
developing a lesson; learner material is unaffected until you port the change to the
top-level `platform/` or `device/`. Learners do these steps by hand in Modules 2–4. These
scripts automate them, add guard rails, and keep the instructor's PKI separate.

```
instructor/
├── setup-mgmt-server.sh, instructor-server.conf.example
├── build-device-image.sh, instructor-device.conf.example
├── write-device-card.sh
├── platform/     instructor's own copy: Containerfile, rootfs/, host/ (host-setup.sh, iotctl)
└── device/       instructor's own copy: iot-firstboot.sh, units, openssl-fips.cnf
```

When it was created, the copies were identical to the learner versions. To see how they
have drifted (from the course root):

```bash
diff -r platform instructor/platform ; diff -r device instructor/device
```

| File | Runs on | Does |
|------|---------|------|
| `setup-mgmt-server.sh` | Instructor's dedicated Ubuntu 24.04 VM | Module 2: host-setup, container build, **instructor root CA** ceremony, intermediate import, verification |
| `instructor-server.conf.example` | — | Server settings (a superset of `instructor/platform/host/iot-host.conf.example`) |
| `build-device-image.sh` | Linux workstation (x86-64 or arm64), no Pi needed | Module 3: Pi OS Lite + FIPS module + device files, self-test, sealed golden image |
| `instructor-device.conf.example` | — | Image settings |
| `write-device-card.sh` | Linux workstation with SD reader | Module 4: flash the image and put a bundle in `bootfs/iot/`, refusing system disks |

## How it stays separate from the learner material

```mermaid
flowchart LR
  subgraph Class["Learner setup (as in the labs)"]
    SV["Learner VM<br/>mgmt.iot.lan"] --- SR["Learner root CA"]
    SD["Learner Pi"] -->|enroll| SV
  end
  subgraph Instr["Instructor (this directory)"]
    IV["Instructor VM<br/>mgmt-instructor.iot.lan"] --- IR["Instructor root CA<br/>(kept offline)"]
    ID["Instructor Pis"] -->|enroll| IV
  end
```

| Boundary | How |
|----------|-----|
| Code | Its own copies of `platform/` and `device/`; no file is shared with the learner tree |
| Machine | Its own dedicated VM. Never reuse a VM you use to rehearse the learner labs |
| Trust | Its own root CA. Bundles carry the instructor root, so an instructor Pi trusts only the instructor server and cannot enroll anywhere else. Devices from a learner-style setup cannot enroll here because tokens exist only on the server that issued them |
| Name | `BROKER_FQDN=mgmt-instructor.iot.lan` by default. The scripts warn if you use the course default `mgmt.iot.lan` (what learners use) or flash a bundle that points at it |
| Network | Set `ADMIN_NET` to your workstation and `IOT_NET` to your bench VLAN. The defaults (each NIC's whole subnet) include every machine on that network |
| Device access | The image has an instructor SSH login (key only) instead of a learner password account. Pre-registration SSH is allowed only from `LAB_NET` |
| Package | Leave this directory out of the learner package: `tar --exclude=iot-course/instructor -czf iot-course.tar.gz iot-course` |

---

## 1. Management server

**You need:** a dedicated Ubuntu 24.04 VM (2 vCPU, 4 GB RAM, 20 GB disk, console access)
that reaches `github.com` and the Ubuntu mirrors, and an ECDSA SSH key on your workstation.

```bash
# On the VM: copy just the instructor/ directory over, then
cd instructor
cp instructor-server.conf.example instructor-server.conf       # edit: IOT_IF, ADMIN_IF, ADMIN_NET, IOT_NET
mkdir admin-keys && cp ~/your-workstation-key.pub admin-keys/$USER.pub
sudo ./setup-mgmt-server.sh -c instructor-server.conf
```

What happens:

1. `instructor/platform/host/host-setup.sh` runs with your config. It hardens the host, builds the
   image (about 10 minutes, mostly compiling the FIPS provider), installs the Quadlet unit,
   and sets up admins, chrony and nftables. ⚠️ Afterwards sshd listens **only** on the
   `ADMIN_IF` address and only for `ADMIN_NET`.
2. The root ceremony runs **interactively**. It uses the same image and `offline-root`
   script as learners, in a container with `--network none`. You set the root key
   passphrase, compare the CSR SHA-256 (the script prints the expected value), and
   confirm signing. An existing root in `ROOT_CA_DIR` is reused.
3. The intermediate is imported. The script waits until the container is healthy,
   prints `iotctl status`, and writes `/etc/iot-mgmt/instructor.info`, which records
   the broker name, IP, FIPS module and root fingerprint.

`-n` stops after step 1 and prints the manual ceremony commands (the learner flow).
Re-running is safe: the image is rebuilt, `/srv/iot/state` is untouched, and the
ceremony is skipped once the intermediate exists.

**Afterwards:** move `ROOT_CA_DIR` to offline media (the script prints the commands).
Then, as your admin user, run `sudo iotctl add-operator`, `sudo iotctl ssh-cert`, and
`sudo iotctl provision dev-<8 hex>`.

## 2. Device image

**You need:** a Linux machine with root, about 10 GB free, and internet. On x86-64,
arm64 emulation is required:

```bash
sudo apt install qemu-user-static binfmt-support parted xz-utils file curl
```

```bash
cd instructor
cp instructor-device.conf.example instructor-device.conf     # edit: INSTRUCTOR_PUBKEY, LAB_NET, PIOS_IMAGE_SHA256
sudo ./build-device-image.sh -c instructor-device.conf
```

Output in `out/`: `<name>.img`, `<name>.img.sha256` and `<name>.IMAGE-INFO.txt` (the
Module 3 `IMAGE-INFO.txt`, filled in automatically). The full log is in `work/<name>.build.log`.

| Step | Detail |
|------|--------|
| Base image | Downloaded and SHA-256-verified. Pin `PIOS_IMAGE_SHA256`; if it is empty, the script uses the `.sha256` published next to the image and warns |
| Packages | `apt full-upgrade` (`APT_UPGRADE=1`), then `mosquitto-clients jq nftables` |
| FIPS module | Verified source tarball, fresh extraction, `./Configure enable-fips && make` **natively for arm64 inside the image** (Security Policy procedure, not a cross-compile). Only `fips.so` is kept. Build tools are installed only for the build and then purged by exact package diff |
| Device files | `instructor/device/` files installed as in Module 3 Step 5; both units enabled |
| Self-test | Runs `iot-firstboot.sh identity` in the image (fipsinstall KATs, provider version, MD5 refused), then a tamper test (wrong recorded hash must fail closed) |
| Accounts | `iotadmin` (locked); `INSTRUCTOR_USER` with your key, passwordless sudo, password locked; Pi OS placeholder `pi` locked |
| Firewall | Module 3 Step 8 ruleset with `LAB_NET` |
| Seal | Module 3 Step 9, then the pre-flight checklist is **enforced** (the build fails if any item fails) |

⏱️ The emulated FIPS build takes 30–90 minutes. To skip it, set `FIPS_SO_PREBUILT` to a
`fips.so` built on a real Pi from the unmodified source; the arm64 ELF type is checked.
Downloads and the build tree are kept in `work/` between runs.

**Differences from a learner-built image (deliberate):** a never-booted Pi OS image would
run three first-boot jobs that a learner's already-booted Pi has finished. The script
disables all three:

- `userconfig.service`: the console wizard would block boot waiting for a new user.
- `regenerate_ssh_host_keys.service`: it deletes all host keys at first boot, and its
  order relative to `iot-identity.service` is undefined, so it could delete the ECDSA key
  the device registers with.
- cloud-init (newer images): it configures users, which are already baked in.

**Pi 5 / FIPS 140-3:** swap in the commented 3.1.2 values in the config. Nothing else changes.

## 3. Flash a card and add a bundle

```bash
# On the server:  sudo iotctl provision dev-3f9a2c01
scp -r admin@<server>:iot-bundles/dev-3f9a2c01 .
sudo ./write-device-card.sh -i out/instructor-pi4-20261129.img -d /dev/sdX -b ./dev-3f9a2c01 -s
```

The script verifies the image hash and checks that the bundle is complete and its device
ID is valid. It shows which server the bundle points at. It refuses disks that hold `/`,
`/boot`, `/home` and similar, refuses non-removable disks (`FORCE=1` overrides), and
refuses disks smaller than the image. You must type the device name to confirm. `-s`
shreds the local bundle once it is on the card. Then boot the Pi, run
`sudo iotctl pending`, compare the fingerprint, and run `sudo iotctl approve <id>`.

`-b` can be left out to flash a blank card (for example for Module 4 Experiment A).

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Locked out of the server after step 1 | `ADMIN_NET` / `ADMIN_IF` wrong | VM console; fix `/etc/nftables.conf` and `/etc/ssh/sshd_config.d/10-iot-admin.conf`; re-run |
| `ceremony asks for a passphrase` | Run without a TTY (e.g. via automation) | Run from an interactive SSH session, or use `-n` |
| `container not healthy after 3 minutes` | Intermediate import failed or broker not starting | `sudo iotctl logs` |
| `arm64 emulation not registered` | qemu-user-static missing | `sudo apt install qemu-user-static binfmt-support` |
| `base image hash mismatch` | Corrupt download or wrong pinned hash | Delete the file in `work/` and retry; recheck the hash on raspberrypi.com |
| Build fails during `apt` | No DNS/network in the chroot | Check the host's `/etc/resolv.conf`; see `work/<name>.build.log` |
| `no /boot/firmware in the image` | Pi OS older than Bookworm | Use a Bookworm or later Lite (64-bit) image |
| WSL2 build fails at `losetup` / binfmt | WSL2 kernel or binfmt limits | Build on a Linux VM instead |
| Pi boots but no SSH | Workstation outside `LAB_NET`, or wrong key | Console login is not possible (passwords locked): rebuild with the correct `LAB_NET` / key |

## Checklist

- [ ] The instructor VM is dedicated, separate from any learner rehearsal VM, and `ADMIN_NET` / `IOT_NET` are narrow.
- [ ] `BROKER_FQDN` is not `mgmt.iot.lan`; `/etc/iot-mgmt/instructor.info` exists.
- [ ] The instructor root CA is on offline media and removed from the VM; the passphrase is stored safely.
- [ ] The image build passed the self-test, tamper test and pre-flight checklist; `IMAGE-INFO.txt` is kept with the image.
- [ ] This directory is excluded from the learner `iot-course.tar.gz`.
- [ ] Lesson changes made in `instructor/platform` or `instructor/device` that are meant for learners have been ported to the top-level copies.
