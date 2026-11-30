# Secure IoT Device Management: A Four-Week Course

Hands-on course for high school students with junior sysadmin and Python skills.
Students build a FIPS-validated IoT management station and register Raspberry Pi 4
devices to it using certificates, mutual TLS and MQTT.

| Week | Lecture | Lab |
|------|---------|-----|
| 1 | [Welcome, concepts, architecture](week01-introduction/lecture.md) | [Online references and research](week01-introduction/lab.md) |
| 2 | [Inside the management platform and its workflows](week02-management-platform/lecture.md) | [Build the management container on your dedicated Ubuntu 24.04 VM](week02-management-platform/lab.md) |
| 3 | [Building the IoT device on a Raspberry Pi 4](week03-device-build/lecture.md) | [Prepare the Pi 4 and capture a golden image](week03-device-build/lab.md) |
| 4 | [First-time registration, step by step](week04-first-registration/lecture.md) | [Clone the image and register a device](week04-first-registration/lab.md) |

## Repository layout

```
iot-course/
├── week01-introduction/        lecture.md, lab.md
├── week02-management-platform/ lecture.md, lab.md
├── week03-device-build/        lecture.md, lab.md
├── week04-first-registration/  lecture.md, lab.md
├── platform/                   management station (container + host setup)
│   ├── Containerfile           two-stage build: validated FIPS provider → runtime
│   ├── rootfs/                 entrypoint, iotctl, registrar, SSH CA, configs
│   └── host/                   host-setup.sh, iotctl wrapper, iot-host.conf.example
├── device/                     Raspberry Pi files provided to students
│   ├── iot-firstboot.sh        identity (every boot) + first-time registration
│   ├── iot-identity.service
│   ├── iot-enroll.service
│   └── openssl-fips.cnf        FIPS-only OpenSSL, scoped to the IoT agent
└── instructor/                 stand-alone instructor server + device image (not for students;
    │                           carries its own copies of platform/ and device/)
    ├── setup-mgmt-server.sh    Week 2 automated, with the instructor's own root CA
    ├── build-device-image.sh   Week 3 golden image built offline (no Pi needed)
    └── write-device-card.sh    flash image + place bundle on bootfs/iot/
```

## Cryptographic modules

| Component | Module | Standard |
|-----------|--------|----------|
| Management station (container) | OpenSSL FIPS Provider 3.1.2, CMVP #4985 | FIPS 140-3 |
| Raspberry Pi 4 devices | OpenSSL FIPS Provider 3.0.9, CMVP #4282 | FIPS 140-2 (Historical since 2026-09-21; used here for teaching) |
| Raspberry Pi 5 devices (future) | OpenSSL FIPS Provider 3.1.2, CMVP #4985 | FIPS 140-3 |

**Moving devices to FIPS 140-3 (Pi 5):** in the Week 3 lab, build `openssl-3.1.2`
(SHA-256 `a0ce69b8b97ea6a35b96875235aa453b966ba3cba8af2de23657d8b6767d6539`) instead of
`3.0.9`, and write `3.1.2` to `/etc/iot/fips.version`. The script, units and management
station are unchanged.

## Equipment per student

- A dedicated Ubuntu 24.04 virtual machine (the management server) with sudo, internet
  access, and console access. Nothing else runs on this VM.
- Raspberry Pi 4 (2 GB+), power supply, network cable, heatsink or fan
- Two microSD cards (16 GB+, the second the same size or larger than the first)
- Laptop with an SD card reader
- Keyboard and monitor for the Pi (recommended for Week 4)

## Instructor preparation

- **Lesson development:** build your own management server and device image, separate
  from class activities, with the scripts in [`instructor/`](instructor/README.md).
  Exclude that directory from the student package
  (`tar --exclude=iot-course/instructor -czf iot-course.tar.gz iot-course`).

- **Before Week 2:** create one dedicated Ubuntu 24.04 VM per student and confirm its
  console access works; decide the classroom
  `ADMIN_NET` and `IOT_NET` ranges; confirm the servers can reach `github.com` (for the
  OpenSSL source) and the Ubuntu package mirrors. If outbound NTP is blocked, tell
  students the school NTP server or have them set `CHRONY_LOCAL_FALLBACK=1`.
- **Before Week 3:** image each SD card with Raspberry Pi OS Lite (64-bit), creating the
  student's account and enabling SSH. Students need internet access from the Pi.
- **Week 4:** have spare blank SD cards for Experiment A (bundle replay).
- Week 1 resource "Everything PKI" (smallstep.com) contains some mild informal language.

## Classroom compromises (taught explicitly in Week 2, section 9)

| In class | In production |
|----------|---------------|
| `ALLOW_NON_FIPS_HOST=1` (VM runs the standard kernel) | The dedicated VM runs in FIPS mode (FIPS kernel + crypto policy); the physical server is unaffected |
| Root ceremony on the student's management VM with `--network none` | Air-gapped root machine; root key in a safe or HSM |
| One virtual network card for admin and IoT traffic | Two virtual network cards on separate admin and IoT networks (VLANs) |
| CA keys stored as files | CA keys in hardware |
| Pre-registration SSH allowed from the lab network | No inbound access before registration |
| Student account left in the golden image | Interactive accounts removed or locked |

## What was tested

The management container's scripts and the device script were exercised end to end on
Ubuntu 24.04 (OpenSSL 3.0.13, Mosquitto 2.0.18), with OpenSSL FIPS providers 3.1.2
(management) and 3.0.9 (device) built from the validated sources. The tests covered
provisioning, enrollment with approval, renewal, revocation, bundle replay, forged
tokens, timestamp skew, and FIPS fail-closed behaviour. The container image build
(`podman build`), Raspberry Pi hardware boot, and `host-setup.sh` on a live server
should be rehearsed once by the instructor before Week 2.
