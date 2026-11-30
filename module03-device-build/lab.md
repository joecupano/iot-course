# Module 3 Lab — Prepare a Raspberry Pi 4 and Make a Golden Image

> **Goal:** install Raspberry Pi OS Lite on a Raspberry Pi 4 connected to your home
> network by Ethernet, add the FIPS module and the provided first-boot script, seal it,
> and capture a reusable image.
> **Time:** about 3.5 hours (about 30 minutes is compiling the FIPS module on the Pi)
> **Keep:** the 📸 outputs, your ❓ answers and your `IMAGE-INFO.txt` in your lab
> notebook, `module03-notes.md`.
> **Check:** [answers.md](answers.md), after you have written your own answers.

---

## What you need

| Item | Notes |
|------|-------|
| Raspberry Pi 4 (2 GB RAM or more) with the official USB-C power supply (5.1 V, 3 A) | A heatsink or case fan helps during compilation |
| An Ethernet cable and a free port on your router (or on a switch connected to it) | The Pi uses Ethernet only in this course |
| A microSD card, 16 GB or larger | This becomes the **golden** card |
| A second microSD card, the same size or larger | Not needed yet; you use it in Module 4 |
| A computer with an SD card reader | The same computer that runs your VM is fine |
| `iot-course.tar.gz` | The same file as Module 2 |
| Your management station from Module 2, running | You need its root certificate later |
| Optional: a monitor with a **micro-HDMI** cable and a USB keyboard | A console for when SSH is not possible. The Pi 4 has micro-HDMI ports, not full-size HDMI |

---

## Step 0 — Install Raspberry Pi OS Lite on the SD card

On your computer, install **Raspberry Pi Imager** from
<https://www.raspberrypi.com/software/> and insert the microSD card that will become the
golden card.

1. **Choose Device:** Raspberry Pi 4.
2. **Choose OS:** *Raspberry Pi OS (other)* → **Raspberry Pi OS Lite (64-bit)**.
3. **Choose Storage:** your microSD card. ⚠️ Double-check that it is the card, not
   another drive.
4. When Imager asks about **OS customisation**, choose **Edit settings** and set:

   | Setting | Value |
   |---------|-------|
   | Hostname | `raspberrypi` (leave the default; each device renames itself when it registers) |
   | Username and password | Your own username and a strong password (not `pi` / `raspberry`) |
   | Wireless LAN | **Leave unconfigured**: we use Ethernet only |
   | Locale settings | Your time zone and keyboard layout |
   | Services → Enable SSH | ✅ **Allow public-key authentication only**, and paste the contents of the ECDSA public key you made in Module 2 Step 0f (`~/.ssh/id_ecdsa.pub`) |

5. Write the card and let Imager verify it.

Put the card in the Pi, connect the Ethernet cable to your router (or switch), and
**then** connect power. The first boot takes a minute or two (it expands the filesystem
and applies your settings, and may reboot once).

### Find the Pi and log in

Try the name first. Pi OS announces itself on the local network (mDNS):

```bash
ssh <you>@raspberrypi.local
```

If that does not work, look for **raspberrypi** in your router's list of connected
devices (often called *DHCP clients* or *Attached devices*) and use its IP address:

```bash
ssh <you>@<pi-ip>
```

> **No luck?** Check that the Ethernet LEDs on the Pi are lit. Attach a monitor and
> keyboard, log in, and run `ip -4 -brief addr`.

📸 Record the Pi's IP address in your notes.

---

## Step 1 — Check the starting point

```bash
uname -m                      # must be aarch64 (64-bit)
grep PRETTY_NAME /etc/os-release
openssl version               # must be 3.x
openssl version -m            # where OpenSSL looks for modules
df -h /                       # how full is the card?
```

📸 Copy the output.

❓ **Q1.** Why must the OS be 64-bit for this course? *(Hint: what did we build the
module for, and which CVE did 3.0.9 fix?)*

---

## Step 2 — Update and install packages

```bash
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y build-essential perl curl ca-certificates mosquitto-clients jq nftables
```

| Package | Why we need it |
|---------|----------------|
| `build-essential`, `perl` | To compile the FIPS module (removed from the work folder before imaging) |
| `mosquitto-clients` | `mosquitto_pub` / `mosquitto_sub`: MQTT over TLS from bash |
| `jq` | Builds and reads JSON messages safely |
| `nftables` | Firewall |

---

## Step 3 — Build the FIPS 140-2 module (OpenSSL FIPS Provider 3.0.9)

```bash
mkdir -p ~/src && cd ~/src
curl -fsSLO https://github.com/openssl/openssl/releases/download/openssl-3.0.9/openssl-3.0.9.tar.gz
echo "eb1ab04781474360f77c318ab89d8c5a03abc38e63d65a603cabbf1b00a1dc90  openssl-3.0.9.tar.gz" | sha256sum -c -
```

The last command **must** print `openssl-3.0.9.tar.gz: OK`. If not, **stop**: do not
build from that file. Delete it, download it again, and check that you copied the hash
exactly. A mismatch that persists means the download is not the validated source (for
example, a proxy changed it). Do not continue until it prints `OK`.

```bash
tar xzf openssl-3.0.9.tar.gz
cd openssl-3.0.9
./Configure enable-fips
time make -j4
```

☕ This takes 20–30 minutes. While you wait, open a second SSH session and watch the
temperature:

```bash
watch -n 10 vcgencmd measure_temp
```

When it finishes:

```bash
ls -l providers/fips.so
```

❓ **Q2.** We built the *whole* OpenSSL source but will only keep `providers/fips.so`.
Why don't we just download a ready-made `fips.so` from somewhere?

---

## Step 4 — Install the module and record its fingerprint

```bash
MODDIR=$(openssl version -m | sed -E 's/.*"(.*)"/\1/')
echo "$MODDIR"
sudo install -m 0644 providers/fips.so "$MODDIR/fips.so"
sudo install -d -m 0755 /etc/iot
sha256sum "$MODDIR/fips.so" | cut -d' ' -f1 | sudo tee /etc/iot/fips.so.sha256
echo 3.0.9 | sudo tee /etc/iot/fips.version
```

📸 Copy the SHA-256 value.

---

## Step 5 — Install the provided device files

Copy the course files to the Pi from your **computer**:

```bash
scp iot-course.tar.gz <you>@<pi-ip>:~
```

Then on the **Pi**:

```bash
cd ~ && tar xzf iot-course.tar.gz
cd ~/iot-course/device
less iot-firstboot.sh          # read it! Module 4 is all about this script

sudo install -m 0644 openssl-fips.cnf      /etc/iot/openssl-fips.cnf
sudo install -m 0755 iot-firstboot.sh      /usr/local/sbin/iot-firstboot.sh
sudo install -m 0644 iot-identity.service  /etc/systemd/system/
sudo install -m 0644 iot-enroll.service    /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable iot-identity.service iot-enroll.service
```

> Do **not** `start` the enroll service now. There is no bundle yet, and it would just
> retry every minute.

---

## Step 6 — Test the FIPS module (identity phase)

Run the identity phase by hand:

```bash
sudo /usr/local/sbin/iot-firstboot.sh identity
```

Expected:

```
iot-firstboot[identity]: FIPS provider 3.0.9 active; self-tests passed; non-approved algorithms refused
iot-firstboot[identity]: generated device private key (EC P-256) inside the FIPS module
```

📸 Copy the output.

Now explore **scoped FIPS**:

```bash
F=/etc/iot/openssl-fips.cnf
OPENSSL_CONF=$F openssl list -providers
echo hello | OPENSSL_CONF=$F openssl md5      # FIPS scope: must FAIL
echo hello | openssl md5                      # normal OS scope: works
echo hello | OPENSSL_CONF=$F openssl sha256   # approved: works
OPENSSL_CONF=$F openssl speed -elapsed -seconds 3 -evp aes-128-gcm 2>/dev/null | tail -2
```

📸 Copy the output. ❓ **Q3.** Explain why the two MD5 commands behave differently.
Keep the AES-GCM speed result; you will compare it with a Pi 5 later.

### Tamper test: watch the device fail closed

```bash
sudo cp /etc/iot/fips.so.sha256 /tmp/fips.sha.bak
echo 0000000000000000000000000000000000000000000000000000000000000000 | sudo tee /etc/iot/fips.so.sha256
sudo /usr/local/sbin/iot-firstboot.sh identity ; echo "exit code: $?"
sudo cp /tmp/fips.sha.bak /etc/iot/fips.so.sha256
sudo /usr/local/sbin/iot-firstboot.sh identity
```

📸 Copy the error line. ❓ **Q4.** If an attacker replaced `fips.so` with a modified
copy, what would happen at the next boot? Why is that better than "keep running anyway"?

> ⚠️ This test created `/etc/iot/device.key`. That key now belongs to *this* boot of
> *this* Pi. It **must not** go into the golden image. You will remove it in Step 9.

---

## Step 7 — Create the `iotadmin` service account

After registration, admins reach the Pi only through the MQTT tunnel, logging in as
`iotadmin` with an 8-hour SSH certificate. The account needs no password.

```bash
sudo useradd -m -s /bin/bash iotadmin
sudo passwd -l iotadmin
sudo passwd -S iotadmin          # the second field should be L (locked)
```

---

## Step 8 — Firewall

Until the device registers, SSH is allowed from **your home network** so you can watch
it in Module 4. After registration, `sshd` listens only on `127.0.0.1`, so this rule
no longer matters. Find your home network range on the Pi:

```bash
ip -4 route | grep -v default      # e.g. "192.168.1.0/24 dev eth0 proto kernel ..."
```

The first field (for example `192.168.1.0/24`) is the range. Your computer's address must
be inside it, or you will lock yourself out.

```bash
LAB_NET=192.168.1.0/24      # <-- replace with your home network range
sudo tee /etc/nftables.conf >/dev/null <<EOF
#!/usr/sbin/nft -f
flush ruleset
table inet filter {
  chain input {
    type filter hook input priority filter; policy drop;
    iif "lo" accept
    ct state established,related accept
    ct state invalid drop
    icmp type { echo-request, destination-unreachable, time-exceeded } accept
    icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-advert, destination-unreachable, packet-too-big, time-exceeded } accept
    udp dport 68 accept                                   # DHCP replies
    ip saddr $LAB_NET tcp dport 22 accept                 # pre-registration SSH (home network only)
  }
  chain forward { type filter hook forward priority filter; policy drop; }
  chain output  { type filter hook output priority filter; policy accept; }
}
EOF
sudo nft -c -f /etc/nftables.conf && sudo systemctl enable --now nftables
sudo systemctl restart nftables
sudo nft list ruleset | head -20
```

Your current SSH session survives because of the `established` rule. Open a **new**
session to confirm you can still get in.

❓ **Q5.** The output chain allows everything. What would you add to allow outgoing
traffic **only** to the management station (ports 8883, 8884, and UDP 123)? Write the rules.

---

## Step 9 — Seal the image ⚠️ (read the whole step first)

Sealing removes everything that must be unique per device. **After this step, do not
boot this card again**: booting would recreate the unique items.

```bash
# 1. Stop anything IoT-related
sudo systemctl stop iot-enroll.service 2>/dev/null || true

# 2. /etc/iot keeps ONLY the three image files
sudo find /etc/iot -mindepth 1 ! -name fips.so.sha256 ! -name fips.version ! -name openssl-fips.cnf -delete
ls -la /etc/iot

# 3. Remove SSH host keys (each clone makes its own at first boot)
sudo rm -f /etc/ssh/ssh_host_*
sudo rm -f /etc/ssh/sshd_config.d/10-iot.conf

# 4. No bundle on the boot partition
sudo rm -rf /boot/firmware/iot

# 5. Empty the machine ID (systemd creates a new one at first boot)
sudo truncate -s 0 /etc/machine-id
[ -f /var/lib/dbus/machine-id ] && [ ! -L /var/lib/dbus/machine-id ] && sudo rm -f /var/lib/dbus/machine-id

# 6. Remove build files and caches
rm -rf ~/src ~/iot-course ~/iot-course.tar.gz
sudo apt clean
sudo journalctl --rotate && sudo journalctl --vacuum-time=1s
sudo find /var/log -type f \( -name '*.log' -o -name '*.gz' \) -exec truncate -s 0 {} + 2>/dev/null || true
```

> **About `/boot/firmware`:** besides the bundle folder, newer Pi OS releases may keep
> the settings you entered in Raspberry Pi Imager in files such as `user-data` on the
> boot partition. They contain your username and password hash, not device secrets.
> Leave them for this course; they are part of the "your own account stays in the image"
> home-lab compromise.

### Pre-flight checklist (all must pass)

```bash
systemctl is-enabled iot-identity.service iot-enroll.service   # enabled, enabled
ls /etc/iot                                    # fips.so.sha256  fips.version  openssl-fips.cnf
ls /etc/ssh/ssh_host_* 2>/dev/null | wc -l     # 0
wc -c < /etc/machine-id                        # 0
ls /boot/firmware/iot 2>/dev/null | wc -l      # 0
id iotadmin                                    # exists
```

📸 Copy the checklist output.

Finally clear your shell history and power off:

```bash
history -c && rm -f ~/.bash_history
sudo poweroff
```

❓ **Q6.** For each item removed in Step 9, explain in one sentence what could go wrong
if it stayed in the golden image.

---

## Step 10 — Capture the golden image (on your computer)

Take the SD card out of the Pi and put it in your computer.

### Linux

```bash
lsblk                                    # find the card, e.g. /dev/sdb (NOT your computer's own disk!)
sudo dd if=/dev/sdX of=golden-pi4-v1.img bs=4M status=progress conv=fsync
sha256sum golden-pi4-v1.img | tee golden-pi4-v1.img.sha256
xz -T0 -k golden-pi4-v1.img              # optional: compressed copy for storage
```

### macOS

```bash
diskutil list                            # find the card, e.g. /dev/disk4
diskutil unmountDisk /dev/disk4
sudo dd if=/dev/rdisk4 of=golden-pi4-v1.img bs=4m
shasum -a 256 golden-pi4-v1.img | tee golden-pi4-v1.img.sha256
```

### Windows

1. Open **Win32 Disk Imager**. Select the SD card's drive letter.
2. Type a file name `golden-pi4-v1.img` and click **Read**.
3. In PowerShell: `certutil -hashfile golden-pi4-v1.img SHA256`

> ⚠️ `dd` with the wrong device name can destroy your computer's disk. If you are not
> 100% sure, ask before pressing Enter.

---

## Step 11 — Write `IMAGE-INFO.txt`

Create a small record that travels with the image:

```text
Image:            golden-pi4-v1.img
SHA-256:          <value from Step 10>
Created by:       <your name>
Date:             <date>
Base OS:          <PRETTY_NAME from Step 1>
FIPS module:      OpenSSL FIPS Provider 3.0.9 (FIPS 140-2, CMVP #4282)
fips.so SHA-256:  <value from Step 4>
Services:         iot-identity.service, iot-enroll.service (enabled)
Notes:            Contains no device keys, SSH host keys, machine-id, or tokens.
```

Label the original SD card **"GOLDEN — DO NOT BOOT"** and store it safely.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `sha256sum -c` says FAILED | Corrupted download | Delete and download again |
| `make` stops with "Killed" | Out of memory | Use `make -j2`; add swap: `sudo dphys-swapfile swapoff; sudo sed -i 's/^CONF_SWAPSIZE=.*/CONF_SWAPSIZE=1024/' /etc/dphys-swapfile; sudo dphys-swapfile setup; sudo dphys-swapfile swapon` |
| `FIPS module not found` | `fips.so` installed in the wrong folder | Re-run Step 4; check `openssl version -m` |
| `active FIPS provider is '', expected 3.0.9` | `/etc/iot/openssl-fips.cnf` missing or wrong | Re-run Step 5 |
| `raspberrypi.local` not found | mDNS blocked or not supported on your computer | Use the IP from your router's device list |
| No IP address / no Ethernet lights | Cable or port | Try another cable and router port; the Pi must be on the same network as the VM |
| SSH asks for a password and rejects it | Imager set *public-key only* but the key was not pasted correctly | Re-image the card with the correct key in **Services → Enable SSH** |
| Locked out after the firewall step | Wrong `LAB_NET` | Use a monitor and keyboard; fix `/etc/nftables.conf`; `sudo systemctl restart nftables` |
| You booted the card after sealing | Unique items were recreated | Repeat Step 9, then capture again |

---

## Checklist

- [ ] The module was built from the hash-verified 3.0.9 source; its SHA-256 is recorded.
- [ ] Identity phase shows `FIPS provider 3.0.9 active`; the tamper test failed closed.
- [ ] `iotadmin` exists and is locked; the firewall is active.
- [ ] The sealing checklist passed; the card was powered off and **not** booted again.
- [ ] `golden-pi4-v1.img` and its SHA-256 exist; `IMAGE-INFO.txt` is filled in.
- [ ] My notes have all 📸 outputs and answers Q1–Q6, checked against [answers.md](answers.md).
