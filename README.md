# Secure IoT Device Management: A Self-Study Course

A hands-on, self-paced course for learners with junior sysadmin and Python skills. In
your own home lab you build a FIPS-validated IoT management station as an **Ubuntu 24.04
Server virtual machine**, then register **Raspberry Pi 4** devices, connected by
Ethernet, to it using certificates, mutual TLS and MQTT.

| Module | Lesson | Lab | Answers |
|--------|--------|-----|---------|
| 1 | [Welcome, concepts, architecture](module01-introduction/lesson.md) | [Online references and research](module01-introduction/lab.md) | [answers](module01-introduction/answers.md) |
| 2 | [Inside the management platform and its workflows](module02-management-platform/lesson.md) | [Create the Ubuntu 24.04 Server VM and build the management station](module02-management-platform/lab.md) | [answers](module02-management-platform/answers.md) |
| 3 | [Building the IoT device on a Raspberry Pi 4](module03-device-build/lesson.md) | [Install Pi OS, prepare the Pi 4 and capture a golden image](module03-device-build/lab.md) | [answers](module03-device-build/answers.md) |
| 4 | [First-time registration, step by step](module04-first-registration/lesson.md) | [Clone the image and register a device](module04-first-registration/lab.md) | [answers](module04-first-registration/answers.md) |

## How to use this course

1. **Work through the modules in order.** Read the lesson first, then do the lab. Each
   lab builds on the one before it.
2. **Keep a lab notebook**: one markdown file per module (`module02-notes.md`, …).
   Paste every output marked 📸 and write your answer to every ❓ question.
3. **Answer first, then check** with the module's `answers.md`. The answers explain the
   reasoning, so read them even when you got it right.
4. **Take the VM snapshots** the Module 2 lab asks for. They turn mistakes into
   five-minute restores.
5. **Go at your own pace.** About one module per week is comfortable. Module 1 is
   reading only, Modules 2–4 are about 3–4 hours each.

Symbols used in the labs: 📸 = save this output in your notes, ❓ = question to
answer, ⚠️ = safety: read before you type.

### Prerequisites

You should be comfortable with the Linux command line (`cd`, `ls`, `sudo`, editing a
file with `nano`), connecting with SSH, and reading a short Bash or Python script. You do
not need any cryptography background. Module 1 teaches what you need.

## Equipment

| Item | Notes |
|------|-------|
| A computer that can run a virtual machine | 64-bit CPU with virtualization enabled, **8 GB RAM or more**, 40 GB free disk. Windows, macOS or Linux |
| A free hypervisor | VirtualBox, VMware Workstation Pro / Fusion, Hyper-V, virt-manager/KVM, or UTM on Apple Silicon (ARM64; untested) |
| Ubuntu Server 24.04 LTS installer ISO | Downloaded in Module 2 |
| A home network | A router that hands out addresses (DHCP), internet access, and **a free Ethernet port** (or a small switch) for the Pi |
| Raspberry Pi 4 (2 GB RAM or more) | With the official USB-C power supply and a heatsink or fan |
| Ethernet cable | The Pi connects by cable, not Wi-Fi |
| Two microSD cards, 16 GB or more | The second must be the same size or larger. A third is handy for the Module 4 experiments |
| SD card reader for your computer | — |
| Monitor with **micro-HDMI** cable, and a USB keyboard | Strongly recommended for Module 4 (the Pi locks down network SSH when it registers) |

The VM runs on your computer with **bridged networking**, so it gets its own address on
your home network, and the Pi (on Ethernet) can reach it directly:

```mermaid
flowchart LR
  R["Home router<br/>(DHCP)"] ---|"Ethernet or Wi-Fi"| PC["Your computer<br/>+ Ubuntu Server VM (bridged)"]
  R ---|"Ethernet cable"| PI["Raspberry Pi 4"]
```

## Repository layout

```
iot-course/
├── module01-introduction/        lesson.md, lab.md, answers.md
├── module02-management-platform/ lesson.md, lab.md, answers.md
├── module03-device-build/        lesson.md, lab.md, answers.md
├── module04-first-registration/  lesson.md, lab.md, answers.md
├── platform/                     management station (container + host setup)
│   ├── Containerfile             two-stage build: validated FIPS provider → runtime
│   ├── rootfs/                   entrypoint, iotctl, registrar, SSH CA, configs
│   └── host/                     host-setup.sh, iotctl wrapper, iot-host.conf.example
├── device/                       Raspberry Pi files used in Module 3
│   ├── iot-firstboot.sh          identity (every boot) + first-time registration
│   ├── iot-identity.service
│   ├── iot-enroll.service
│   └── openssl-fips.cnf          FIPS-only OpenSSL, scoped to the IoT agent
└── instructor/                   course author's tooling, not needed by learners
                                  (see instructor/README.md; excluded from the learner package)
```

The labs refer to the course files as `iot-course.tar.gz`. If you have the folder
instead (for example from `git clone`), pack it without the author tooling:
`tar --exclude=iot-course/instructor -czf iot-course.tar.gz iot-course`.

## Cryptographic modules

| Component | Module | Standard |
|-----------|--------|----------|
| Management station (container) | OpenSSL FIPS Provider 3.1.2, CMVP #4985 | FIPS 140-3 |
| Raspberry Pi 4 devices | OpenSSL FIPS Provider 3.0.9, CMVP #4282 | FIPS 140-2 (Historical since 2026-09-21; used here for learning) |
| Raspberry Pi 5 devices (future) | OpenSSL FIPS Provider 3.1.2, CMVP #4985 | FIPS 140-3 |

**Moving devices to FIPS 140-3 (Pi 5):** in the Module 3 lab, build `openssl-3.1.2`
(SHA-256 `a0ce69b8b97ea6a35b96875235aa453b966ba3cba8af2de23657d8b6767d6539`) instead of
`3.0.9`, and write `3.1.2` to `/etc/iot/fips.version`. The script, units and management
station are unchanged.

## Home-lab compromises (explained in Module 2, section 9)

| In this course | In production |
|----------------|---------------|
| `ALLOW_NON_FIPS_HOST=1` (VM runs the standard kernel) | The dedicated VM runs in FIPS mode (FIPS kernel + crypto policy) |
| The VM runs on your everyday computer | A dedicated hypervisor in a locked server room |
| Root ceremony on the management VM with `--network none` | Air-gapped root machine; root key in a safe or HSM |
| One bridged virtual network card for admin and IoT traffic, on your home network | Two virtual network cards on separate admin and IoT networks (VLANs) |
| CA keys stored as files (and inside VM snapshots) | CA keys in hardware |
| Pre-registration SSH allowed from your home network | No inbound access before registration |
| Your own Pi account left in the golden image | Interactive accounts removed or locked |

## What was tested

The management container's scripts and the device script were exercised end to end on
Ubuntu 24.04 (OpenSSL 3.0.13, Mosquitto 2.0.18), with OpenSSL FIPS providers 3.1.2
(management) and 3.0.9 (device) built from the validated sources. The tests covered
provisioning, enrollment with approval, renewal, revocation, bundle replay, forged
tokens, timestamp skew, and FIPS fail-closed behaviour.

Not yet tested end to end: the container image build (`podman build`) and
`host-setup.sh` on a freshly installed VM under each listed hypervisor, booting on real
Raspberry Pi 4 hardware, and UTM on Apple Silicon. If you hit a problem, note the
hypervisor, versions and the exact error in your lab notebook. That record is what makes
a problem fixable.
