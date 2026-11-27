# Week 4 Lab — Clone the Golden Image and Register a New Device

> **Goal:** write your golden image to a new SD card, give it a one-time identity
> bundle, boot it in your Raspberry Pi 4, verify it with out-of-band checking, approve
> it, and prove that it is now a trusted, locked-down member of your fleet.
> **Time:** about 2 hours
> **Deliverable:** `week04-<yourname>.md` with the 📸 outputs and ❓ answers.

---

## What you need

| Item | From |
|------|------|
| Your running management station | Week 2 (`sudo iotctl status` shows everything running) |
| `golden-pi4-v1.img` and its SHA-256 | Week 3 |
| A blank SD card, same size or larger than the golden card | Teacher |
| Raspberry Pi 4, network cable, power | — |
| Keyboard and monitor for the Pi (recommended), or SSH from the lab network | — |
| Laptop with an SD card reader | — |

You will use **three windows**:

| Window | Where | What it shows |
|--------|-------|---------------|
| **A** | SSH to the management station | Container log |
| **B** | SSH to the management station | Operator view of device status (MQTT) |
| **C** | Pi console (or SSH to the Pi before it registers) | Device log |

---

## Step 1 — Verify the golden image, then write the copy

**Never write an image you have not verified.** On your laptop:

```bash
sha256sum -c golden-pi4-v1.img.sha256          # Linux  → golden-pi4-v1.img: OK
shasum -a 256 golden-pi4-v1.img                # macOS  → compare with IMAGE-INFO.txt
```

Write it to the **new** card (not the golden one!):

| OS | Command |
|----|---------|
| Linux | `lsblk` → `sudo dd if=golden-pi4-v1.img of=/dev/sdX bs=4M status=progress conv=fsync` |
| macOS | `diskutil list` → `diskutil unmountDisk /dev/diskN` → `sudo dd if=golden-pi4-v1.img of=/dev/rdiskN bs=4m` |
| Any | Raspberry Pi Imager → *Choose OS* → **Use custom** → pick the `.img` → when asked about OS customization choose **NO** |

> ⚠️ **Do not apply Raspberry Pi Imager's OS customization.** It changes users,
> hostnames and SSH settings and would undo part of your golden image.

❓ **Q1.** Why do we check the SHA-256 *before* writing, not only after?

---

## Step 2 — Provision the device on the management station

In **Window A**, invent a device ID (`dev-` plus 8 random hex characters) and provision it:

```bash
ID=dev-$(openssl rand -hex 4); echo $ID
sudo iotctl provision $ID
ls -l ~/iot-bundles/$ID/
```

You should see five files: `broker.conf`, `device-id`, `enroll-token`, `root_ca.crt`,
`ssh_user_ca.pub`.

```bash
cat ~/iot-bundles/$ID/broker.conf
cat ~/iot-bundles/$ID/device-id
sudo iotctl list
```

📸 Copy the `iotctl list` output (your token appears under *Outstanding enrollment tokens*).

❓ **Q2.** Which of the five files is secret? What would an attacker need, *in addition to*
that file, to register a device of their own?

---

## Step 3 — Put the bundle on the new card's boot partition

Copy the bundle to your laptop:

```bash
scp -r <you>@<server-ip>:~/iot-bundles/<your-device-id> .
```

Re-insert the **new** card in your laptop (if it is not still there). A drive named
**`bootfs`** appears. Create a folder named exactly **`iot`** on it and copy the five
files inside:

```
bootfs/
├── config.txt, cmdline.txt, …      (leave these alone)
└── iot/
    ├── broker.conf
    ├── device-id
    ├── enroll-token
    ├── root_ca.crt
    └── ssh_user_ca.pub
```

Eject the card safely. Then **delete the bundle from your laptop** (it contains a secret):

```bash
rm -rf ./<your-device-id>
```

❓ **Q3.** Why does the bundle go on `bootfs` instead of the Linux root filesystem?

---

## Step 4 — Get ready to watch

**Window A** (station log, leave it running):

```bash
sudo journalctl -fu iot-mgmt
```

**Window B** (operator view, leave it running):

```bash
mosquitto_sub -h 127.0.0.1 -p 8885 --cafile ~/.iot/root_ca.crt \
  --cert ~/.iot/operator.crt --key ~/.iot/operator.key -t 'devices/+/status' -v
```

> If it says your operator certificate expired (they last 30 days), run
> `sudo iotctl add-operator` again.

---

## Step 5 — Boot the Pi

Insert the new card into the Pi 4, connect the network cable, then power on.

In **Window C**, log in at the console with your usual Pi account (or SSH to the Pi
from the lab network; pre-registration SSH is allowed by the firewall) and watch:

```bash
journalctl -f -u iot-identity -u iot-enroll
```

You should see, in order:

```
iot-firstboot[identity]: FIPS provider 3.0.9 active; self-tests passed; non-approved algorithms refused
iot-firstboot[identity]: generated device private key (EC P-256) inside the FIPS module
iot-firstboot[identity]: generated SSH host key (ECDSA P-256)
iot-firstboot[enroll]: imported provisioning bundle from the boot partition
iot-firstboot[enroll]: device dev-xxxxxxxx registering with mgmt-<you>.iot.lab (10.x.x.x)
iot-firstboot[enroll]: clock synchronized: 2026-…
iot-firstboot[enroll]: CSR key fingerprint: 8dade733e5ba5393   (operator: compare with 'sudo iotctl pending')
iot-firstboot[enroll]: request accepted — waiting for an operator to run: sudo iotctl approve dev-xxxxxxxx
```

In **Window A** you should see `[registrar] dev-xxxxxxxx: valid enrollment request received`.

📸 Copy the device log up to "waiting for an operator".

❓ **Q4.** The log says *generated device private key*. Where is that key, and who
besides this Pi has ever seen it?

---

## Step 6 — Out-of-band verification and approval

In a new station window:

```bash
sudo iotctl pending
```

```
dev-xxxxxxxx   received 2026-11-27T…  CSR key 8dade733e5ba5393
```

**Compare** the 16-character fingerprint with the one on the Pi's console
(also saved in `/etc/iot/csr-fingerprint`).

- ✅ **They match** → the request really came from the Pi in front of you:

  ```bash
  sudo iotctl approve <your-device-id>
  ```

- ❌ **They do not match** → someone else used your bundle! Reject it (this also
  destroys the token) and tell your teacher:

  ```bash
  sudo iotctl reject <your-device-id>
  ```

📸 Copy the `pending` line and the matching fingerprint from the device.

❓ **Q5.** Why is comparing the fingerprint on the console safer than just approving
whatever request shows up?

---

## Step 7 — Watch trust being established

Within a few seconds:

**Window C (device):**
```
iot-firstboot[enroll]: certificates verified and installed (expires …)
iot-firstboot[enroll]: SSH locked to 127.0.0.1 with certificate-only login (user iotadmin)
iot-firstboot[enroll]: REGISTRATION COMPLETE — mutual TLS on port 8883 works
```

**Window A (station):** `certificate and SSH host certificate issued; token retired`,
then `New client connected … as dev-xxxxxxxx (… u'dev-xxxxxxxx')` on port 8883.

**Window B (operator):**
```
devices/dev-xxxxxxxx/status {"state":"enrolled","ts":1764…}
```

📸 Copy all three. ❓ **Q6.** In the Mosquitto log line, `u'dev-xxxxxxxx'` is the
username. Where did the broker get it, given that the device never sent a password?

---

## Step 8 — Inspect the registered device

At the **Pi console** (SSH from the network no longer works; see Step 9):

```bash
hostname                                         # now dev-xxxxxxxx
sudo ls -l /etc/iot/
ls /boot/firmware/iot 2>&1                       # bundle is gone
F=/etc/iot/openssl-fips.cnf
sudo OPENSSL_CONF=$F openssl x509 -in /etc/iot/device.crt -noout \
     -subject -issuer -dates -ext basicConstraints,keyUsage,extendedKeyUsage
ssh-keygen -L -f /etc/ssh/ssh_host_ecdsa_key-cert.pub | sed -n '1,8p'
cat /etc/ssh/sshd_config.d/10-iot.conf
systemctl is-enabled iot-enroll.service          # disabled
```

📸 Copy the certificate details and the `ls -l /etc/iot` output.

❓ **Q7.** Find these in the certificate output and explain each: the subject, the
issuer, how long it is valid, `CA:FALSE`, and `TLS Web Client Authentication`.
Is `enroll-token` still there? Why not?

---

## Step 9 — Prove the lock-down

From your **laptop** or the station, try to SSH to the Pi's IP address:

```bash
ssh <you>@<pi-ip>
```

It should fail (connection refused), because `sshd` now listens only on `127.0.0.1`.
In later weeks you will reach it through the MQTT tunnel with your 8-hour SSH
certificate, logging in as `iotadmin`.

On the station:

```bash
sudo iotctl list
```

📸 Your device should be listed under **Valid device certificates**.

---

## Step 10 — Reboot test

At the Pi console:

```bash
sudo reboot
# after it comes back, log in at the console:
journalctl -b -u iot-identity -u iot-enroll --no-pager
```

You should see the identity phase run again (FIPS self-tests every boot) and **no**
new key generated. The enroll service is skipped because `/etc/iot/enrolled` exists.

❓ **Q8.** Why should the FIPS self-tests run on every boot, even after registration?

---

## Step 11 — Experiments (do at least two; your teacher may demonstrate the rest)

**A. Replay the bundle.** Ask your teacher for a second golden copy. Put your **same,
already-used** bundle on it and boot it. Watch both logs.
Expected: the station says `rejected enroll request: no outstanding enrollment token`,
and the device may print `issued certificate is not for this device's key`. ❓ Which two
independent defenses did you just see?

**B. Wrong clock.** On a fresh provisioned copy, before first boot, disconnect the
station's chrony (teacher only), or watch a classmate's device that cannot sync.
❓ What does the device log, and why is it right to refuse to continue?

**C. Revocation.** On the station:
```bash
sudo iotctl revoke <your-device-id> keyCompromise
```
Watch Window A: the CRL is regenerated and the broker restarts. At the Pi console:
```bash
sudo OPENSSL_CONF=/etc/iot/openssl-fips.cnf mosquitto_pub -h $(awk -F= '/BROKER_FQDN/{print $2}' /etc/iot/broker.conf) \
  -p 8883 --cafile /etc/iot/root_ca.crt --cert /etc/iot/device.crt --key /etc/iot/device.key \
  -t "devices/$(hostname)/status" -m test ; echo "exit code: $?"
```
❓ What happens and why? *(To use this Pi again you would provision a new ID and
re-image the card.)*

**D. Reject flow.** Provision a second ID, boot a copy with its bundle, then run
`sudo iotctl reject <id>` instead of approving. ❓ What happened to the token?

---

## Troubleshooting

| Device log says | What to check |
|-----------------|---------------|
| `no provisioning bundle` | Folder on `bootfs` must be named exactly `iot`, containing all five files |
| `bundle is incomplete` | One file missing; copy the whole folder again |
| `clock did not synchronize …` | Station: `chronyc tracking`; config has `CHRONY_LOCAL_FALLBACK=1`; Pi can reach the station on UDP 123 (`IOT_NET` correct?) |
| `could not reach …:8884 — will retry` | Pi network cable or IP; station firewall `IOT_NET`; `sudo ss -tlnp \| grep 888` on the station |
| Stuck at `waiting for an operator` | Run Step 6 |
| Nothing after "registering…", and the station says `token proof (HMAC) invalid` | The bundle files were edited or mixed with another device's; provision again |
| Station says `enrollment token expired` | More than 7 days since provisioning; `sudo iotctl unprovision <id>` then provision again |
| `FIPS module file has changed…` | The image was modified after sealing; re-image from the verified golden image |

---

## Wrap-up: what you built in four weeks

```mermaid
flowchart LR
  ROOT["Offline root CA"] --> MS["FIPS 140-3 management station<br/>(container, read-only, CA,<br/>registrar, SSH CA, approvals)"]
  MS <==>|mutual TLS| PI["FIPS 140-2 Pi 4 device<br/>(own key, own cert,<br/>locked-down SSH)"]
```

❓ **Final reflection (half a page):** Explain to a non-technical school administrator,
in plain language, why this Raspberry Pi can now be trusted, and what would happen if it
were stolen tomorrow.

---

## Checklist

- [ ] Golden image verified by SHA-256 before writing.
- [ ] Device provisioned; bundle placed on `bootfs/iot/`; laptop copy deleted.
- [ ] Fingerprints compared **before** approving.
- [ ] Device registered: certificate installed, token destroyed, SSH locked to localhost.
- [ ] Operator view showed `{"state":"enrolled"}` over MQTT.
- [ ] Reboot test passed; at least two experiments done.
- [ ] My report has all 📸 outputs and answers Q1–Q8 plus the reflection.
