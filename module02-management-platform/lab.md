# Module 2 Lab — Build the IoT Management Station

> **Goal:** create an Ubuntu 24.04 Server virtual machine (VM) on your own computer and
> turn it into a working, FIPS 140-3 management station: hardened host, running
> container, your own certificate authority, and admin credentials.
> **Time:** 3–4 hours: about 1 hour for Step 0 (creating the VM), then 2–3 hours for
> the rest (about 15 minutes of that is the image compiling the FIPS module).
> **Keep:** the outputs marked 📸 and your answers to the ❓ questions in your lab
> notebook, `module02-notes.md`.
> **Check:** [answers.md](answers.md), after you have written your own answers.

---

## Before you start: lab safety ⚠️

This lab **changes how SSH works on your server**. Do these three things first:

1. **Keep two SSH sessions open** the whole time. Do all the work in one. Do not close
   the other until you have proven you can log in again at Step 7.
2. **Know your console.** The VM's console is the window your hypervisor opens for it
   (VirtualBox, VMware, Hyper-V, virt-manager or UTM). It works even when SSH and the
   firewall do not, so you can always fix a lockout from there.
3. Read each step completely **before** typing the commands.

### What you need

| Item | How to check |
|------|--------------|
| A computer that can run a VM: 64-bit CPU with virtualization enabled, 8 GB RAM or more (the VM gets 4 GB), 40 GB free disk | Your hypervisor starts a VM without complaining about VT-x / AMD-V |
| A hypervisor (all free for personal use): VirtualBox, VMware Workstation Pro / Fusion, Hyper-V (Windows Pro), virt-manager/KVM (Linux) or UTM (Apple Silicon Macs) | It is installed and opens |
| Your home network with a router that hands out addresses (DHCP) and internet access | Your computer is online |
| The course files: the `iot-course` folder or `iot-course.tar.gz` | `ls iot-course` shows `platform/` and `module0*` folders |
| An SSH client on your computer | `ssh -V` (built in on Linux, macOS and Windows 10/11) |

> **Apple Silicon Macs:** use UTM with the **ARM64** Ubuntu Server image. The course is
> written for x86-64. The ARM64 build should work the same way, but it has not been
> tested.

---

## Step 0 — Create your management server VM

### 0a. Download and verify Ubuntu Server

Download **Ubuntu Server 24.04 LTS** (not Desktop) from <https://ubuntu.com/download/server>,
together with the `SHA256SUMS` file from the same release folder. Check the download:

```bash
sha256sum -c SHA256SUMS --ignore-missing          # Linux
shasum -a 256 ubuntu-24.04*-live-server-*.iso     # macOS: compare with SHA256SUMS
```

On Windows (PowerShell): `Get-FileHash .\ubuntu-24.04*-live-server-amd64.iso`, then
compare the result with the matching line in `SHA256SUMS`.

❓ **Q0.** You will check a SHA-256 hash at least four more times in this course. What
exactly does a matching hash prove, and what does it *not* prove?

### 0b. Create the VM

| Setting | Value |
|---------|-------|
| Name | `iot-mgmt` |
| Type / OS | Linux, Ubuntu (64-bit) |
| CPUs | 2 (4 if you can spare them; the image build compiles code) |
| Memory | 4096 MB |
| Disk | 30 GB, dynamically allocated |
| Network | **Bridged** to the network adapter your computer uses to reach your router (see below) |
| Boot media | The Ubuntu Server ISO |

**Bridged networking is the most important setting in this lab.** With bridged
networking the VM appears on your home network as if it were a separate computer, with
its own IP address from your router. Your Raspberry Pi (Module 3) must be able to reach
it directly. The default "NAT" mode hides the VM behind your computer, and the Pi
could not reach it.

| Hypervisor | Where to set bridged networking |
|------------|---------------------------------|
| VirtualBox | VM **Settings → Network → Adapter 1 → Attached to: Bridged Adapter**, then pick your Ethernet or Wi-Fi adapter |
| VMware Workstation / Player | VM **Settings → Network Adapter → Bridged** (tick "Replicate physical network connection state" on laptops) |
| VMware Fusion | VM **Settings → Network Adapter → Bridged Networking → Autodetect** |
| Hyper-V | **Virtual Switch Manager → New → External**, bound to your physical adapter. Use a *Generation 2* VM and set **Secure Boot template: Microsoft UEFI Certificate Authority** |
| virt-manager / KVM | NIC **Network source: Bridge device** (for example `br0`). Avoid *macvtap*: with macvtap the computer running the VM cannot reach the VM |
| UTM | VM **Settings → Network → Network Mode: Bridged (Advanced)** |

> **Wi-Fi note:** some Wi-Fi adapters and access points do not handle bridged VMs well.
> If, in Module 4, your Pi cannot reach the VM, connect your computer to the router with
> an Ethernet cable and bridge to that adapter instead.

### 0c. Install Ubuntu Server

Start the VM and follow the installer. The answers that matter:

| Installer screen | Choose |
|------------------|--------|
| Type of installation | **Ubuntu Server** (not "minimized") |
| Network | Leave DHCP on. Note the IPv4 address it shows, for example `192.168.1.50/24` |
| Storage | Use the entire disk (the default LVM layout is fine) |
| Profile | Your name; server name `iot-mgmt`; a username and a strong password |
| Ubuntu Pro | Skip for now |
| SSH | ✅ **Install OpenSSH server** |
| Featured server snaps | Select **none** |

When it finishes, choose **Reboot Now** (remove the ISO from the virtual drive if asked).

### 0d. First login and updates

Log in at the VM console, then:

```bash
sudo apt update && sudo apt full-upgrade -y
ip -4 -brief addr                # interface name and IP address
df -h /                          # free space on the root filesystem
```

The Ubuntu installer often leaves part of the disk unused. If `df` shows the root
filesystem smaller than about 25 GB, give it the rest of the disk (the image build
needs the space):

```bash
sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv
df -h /
```

### 0e. Give the VM an address that never changes

The VM's IP address ends up **inside every device bundle** and in the broker's
configuration. If it changes later, your devices can no longer find the station.

**Option 1 (recommended): DHCP reservation in your router.** Find the VM's MAC
address with `ip link` (the `link/ether` value of your interface). In your router's
admin page, look for *DHCP reservation*, *Address reservation* or *Static lease*, and
reserve the VM's current IP for that MAC.

**Option 2: static address on the VM.** Pick a free address *outside* your router's
DHCP range and create `/etc/netplan/60-static.yaml` (replace the interface name and
addresses with yours):

```yaml
network:
  version: 2
  ethernets:
    enp0s3:
      dhcp4: false
      addresses: [192.168.1.50/24]
      routes: [{to: default, via: 192.168.1.1}]
      nameservers: {addresses: [192.168.1.1]}
```

```bash
sudo chmod 600 /etc/netplan/60-static.yaml
echo 'network: {config: disabled}' | sudo tee /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
sudo netplan try                 # press Enter within 120 s to keep it, or it rolls back
```

Then reboot the VM and confirm the address with `ip -4 -brief addr`.

### 0f. Log in with an SSH key

On **your computer** (not the VM), create an ECDSA key if you do not have one. The course
avoids Ed25519 because it is not available in our FIPS modules:

```bash
ssh-keygen -t ecdsa -b 384
```

Copy the public key to the VM (replace user and IP):

```bash
ssh-copy-id <you>@192.168.1.50                       # Linux / macOS
```

```powershell
# Windows PowerShell (no ssh-copy-id):
type $env:USERPROFILE\.ssh\id_ecdsa.pub | ssh <you>@192.168.1.50 "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys"
```

Now `ssh <you>@192.168.1.50` must log you in **without asking for your password**
(it may ask for the key's passphrase). Do the rest of this lab over SSH from your
computer. Copying and pasting is much easier than in the console window.

### 0g. Snapshot

Shut the VM down (`sudo poweroff`), take a snapshot named **`clean-install`** in your
hypervisor, then start it again. If anything later goes badly wrong, restore this
snapshot and continue from Step 1.

📸 Record in your notes: hypervisor, VM IP address and prefix (for example
`192.168.1.50/24`), interface name, your computer's IP address, and your router's IP.

---

## Step 1 — Get the course files onto the server

If you have the course as a folder (for example from `git clone`), first pack it,
leaving out the course author's tools, which you do not need:

```bash
tar --exclude=iot-course/instructor -czf iot-course.tar.gz iot-course
```

From **your computer**:

```bash
scp iot-course.tar.gz <you>@<server-ip>:~
```

On the **server**:

```bash
cd ~
tar xzf iot-course.tar.gz
ls iot-course
```

You should see `device/`, `platform/`, and the `module0X-*` folders.

---

## Step 2 — Explore before you build

Being able to read a build before you run it is a professional habit. Open these files
(`less` or `nano`) and answer the questions:

```bash
cd ~/iot-course/platform
less Containerfile
less rootfs/etc/ssl/openssl-fips.cnf
less rootfs/etc/mosquitto/mosquitto.conf.tmpl
less rootfs/usr/local/lib/iot/device_acl.template
```

❓ **Q1.** In the `Containerfile`, which line proves the downloaded OpenSSL source is the
genuine validated release? What happens if the hash does not match?

❓ **Q2.** In `openssl-fips.cnf`, which provider is *not* listed, and why does that make
MD5 unavailable?

❓ **Q3.** In the Mosquitto template, which listener has `allow_anonymous true`? Why is
that safe in our design? *(Hint: lesson section 5.)*

❓ **Q4.** In the ACL template, what does `pattern write devices/%u/status` allow?

---

## Step 3 — Learn your network

```bash
ip -4 -brief addr
echo "I am connected from: ${SSH_CLIENT%% *}"
```

📸 Record: the interface name (for example `enp0s3` or `ens33`), the server IP with its
prefix (for example `192.168.1.50/24`), and the "connected from" address (your computer).

Your VM has **one** virtual network card, bridged to your home network, so the same
interface is both the "admin side" and the "IoT side". Your computer, the VM and (in
Module 3) the Raspberry Pi are all on the same home subnet. That is fine for this lab.

> ⚠️ **Lockout check:** the firewall will allow SSH **only from the server's own subnet**
> unless you say otherwise. With bridged networking your computer is normally inside it
> (for example server `192.168.1.50/24`, computer `192.168.1.23`). If the "connected
> from" address is **not** in the server's subnet (for example you used NAT with port
> forwarding, or your computer is on a guest Wi-Fi network), fix the networking first
> (Step 0b), or set `ADMIN_NET` in Step 5 to a range that includes your computer.
> Likewise `IOT_NET` must include the address your Raspberry Pi will get. On a single
> home network it does.

---

## Step 4 — Register yourself as an administrator

The setup script creates or updates one admin account for each public key it finds in
`admin-keys/`. The **file name must be your Linux username**, so that your existing
account is the one updated.

```bash
mkdir -p ~/admin-keys
whoami                                      # e.g. jsmith
```

Copy the public key you log in with into `~/admin-keys/<username>.pub`. If you
logged in with a key, it is already in your `authorized_keys`:

```bash
head -1 ~/.ssh/authorized_keys > ~/admin-keys/$(whoami).pub
cat ~/admin-keys/$(whoami).pub
```

❓ **Q5.** Why does the script refuse to run if `admin-keys/` is empty?

---

## Step 5 — Write your configuration

```bash
cp ~/iot-course/platform/host/iot-host.conf.example ~/iot-host.conf
nano ~/iot-host.conf
```

Set at least these values (use **your** interface name and username):

```bash
BROKER_FQDN=mgmt.iot.lan
IOT_IF=enp0s3                  # your interface name from Step 3
ADMIN_IF=enp0s3                # the same interface
ADMIN_KEYS_DIR=/home/<yourname>/admin-keys
ALLOW_NON_FIPS_HOST=1          # your VM is not in FIPS mode
CHRONY_LOCAL_FALLBACK=1        # keep serving time to the Pi even if outside NTP is unreachable
# ADMIN_NET=...                # ONLY if the Step 3 lockout check says so
# IOT_NET=...                  # ONLY if your Pi is on a different subnet
```

`mgmt.iot.lan` is a made-up name that only your devices use. They learn it from the
device bundle, so you do not need to add it to your router or DNS.

Leave the `FIPS_*` lines at their defaults (FIPS 140-3, provider 3.1.2, certificate #4985).

❓ **Q6.** What does `ALLOW_NON_FIPS_HOST=1` allow, and why would it be **wrong** in a
real government deployment? *(Lesson section 9.)*

---

## Step 6 — Run the setup

```bash
cd ~/iot-course/platform
sudo ./host/host-setup.sh -c ~/iot-host.conf
```

What happens (watch for each `[+]` line):

1. Checks: FIPS mode (you will see a warning, because you allowed a non-FIPS host),
   network, admin keys.
2. Installs `podman`, `nftables`, `chrony`, `auditd`.
3. **Builds the image.** It downloads `openssl-3.1.2.tar.gz`, checks its SHA-256,
   and compiles the FIPS module. ☕ This takes a while.
4. Installs the Quadlet unit `/etc/containers/systemd/iot-mgmt.container`.
5. Hardens SSH (keys only, admin group only), configures chrony, writes the firewall.
6. Starts the container.

📸 Copy the last 15 lines of output into your notes.

❓ **Q7.** Find the line `SSH will be accepted ONLY from …`. Is your computer inside
that range?

---

## Step 7 — Prove you can still log in

In a **new** terminal on your computer (keep the old sessions open!):

```bash
ssh <you>@<server-ip>
```

✅ If it works, you can relax. ❌ If it fails, **do not close your existing sessions.**
Check `sudo nft list ruleset` and `sudo sshd -T | grep -i -e listen -e allowgroups`. If
every session is gone, log in at the VM console, fix the cause (usually `ADMIN_NET`), and
re-run the setup script. As a last resort, restore the `clean-install` snapshot.

---

## Step 8 — Watch the container wait for its CA

```bash
sudo systemctl status iot-mgmt --no-pager
sudo iotctl logs 20
```

You should see:

```
FIPS: OpenSSL FIPS Provider 3.1.2 active (CMVP cert 4985, FIPS 140-3); self-tests passed; non-approved algorithms refused
first start: generating intermediate CA key (P-256) and CSR
WAITING: intermediate CA not yet signed by the offline root.
  Intermediate CSR SHA-256: 2c22…b39f
```

📸 Copy the FIPS line and the CSR SHA-256 line.

---

## Step 9 — The root ceremony

In production this happens on a separate, air-gapped computer. In this course you run the
**same container image** on your server with **networking switched off**
(`--network none`), so the root key is still created inside the FIPS module and the
container cannot talk to anything.

```bash
mkdir -p ~/root-ca
sudo iotctl show-csr > ~/root-ca/intermediate.csr
IMG=localhost/iot-mgmt:fips-3.1.2
```

**9a. Create the root CA** (you will choose a passphrase; use at least 12 characters and
**do not forget it**):

```bash
sudo podman run --rm -it --network none --entrypoint /usr/local/sbin/offline-root \
  -v ~/root-ca:/root-ca:Z $IMG init
```

**9b. Sign the intermediate.** Before you type `y`, **compare** the CSR SHA-256 it prints
with the one from Step 8. They must match exactly.

```bash
sudo podman run --rm -it --network none --entrypoint /usr/local/sbin/offline-root \
  -v ~/root-ca:/root-ca:Z $IMG sign /root-ca/intermediate.csr
```

📸 Copy the root certificate's subject, expiry and SHA-256 fingerprint (printed by `init`).

❓ **Q8.** What attack does comparing the two CSR hashes protect against?

---

## Step 10 — Import the intermediate and go live

```bash
sudo iotctl import-ca ~/root-ca/root_ca.crt ~/root-ca/intermediate.crt
sleep 10
sudo iotctl logs 25
sudo iotctl status
sudo iotctl fips-status
```

Look for `broker certificate issued`, `CRL regenerated`, `mosquitto … running`, `ready`,
and `[registrar] connected to broker`.

📸 Copy the output of `sudo iotctl status`.

---

## Step 11 — Test the security yourself

Set two shell variables first (use your values):

```bash
IP=<your-server-ip>; FQDN=mgmt.iot.lan
```

**11a. TLS works and the certificate chain is valid**

```bash
openssl s_client -connect $IP:8884 -servername $FQDN -CAfile ~/root-ca/root_ca.crt </dev/null 2>/dev/null \
  | grep -E "Protocol|Cipher is|Verify return code"
```

Expect `TLSv1.3`, an `AES_…_GCM` cipher, and `Verify return code: 0 (ok)`.

**11b. A non-approved cipher is refused (FIPS proof)**

```bash
openssl s_client -connect $IP:8884 -ciphersuites TLS_CHACHA20_POLY1305_SHA256 </dev/null 2>&1 | grep -m1 -i alert
```

Expect `handshake failure`. ChaCha20 is a good cipher, but it is **not FIPS-approved**,
so the broker cannot use it.

**11c. The device port demands a certificate**

Your server does not know the name `mgmt.iot.lan` yet, so add it first:

```bash
grep -q " $FQDN\$" /etc/hosts || echo "$IP $FQDN" | sudo tee -a /etc/hosts
sudo apt-get install -y mosquitto-clients
mosquitto_sub -h $FQDN -p 8883 --cafile ~/root-ca/root_ca.crt -t '#' -W 5; echo "exit code: $?"
```

Expect an error and a non-zero exit code (not 27): no certificate, no entry.

**11d. Port 8885 is local-only**

```bash
sudo ss -tlnp | grep -E ':888[345]'
```

📸 Copy this output. ❓ **Q9.** Which address is 8885 bound to, and why?

---

## Step 12 — Get your admin credentials

**12a. Operator MQTT certificate** (your key is generated on the host, by you):

```bash
sudo iotctl add-operator
ls -l ~/.iot/
mosquitto_sub -h 127.0.0.1 -p 8885 --cafile ~/.iot/root_ca.crt \
  --cert ~/.iot/operator.crt --key ~/.iot/operator.key -t 'devices/+/status' -v -W 5
echo "exit code: $?"      # 27 = connected fine, then timed out because no devices exist yet
```

**12b. SSH certificate for device access (used in later modules)**

```bash
ssh-keygen -t ecdsa -b 256 -f ~/.ssh/id_ecdsa_iot -N ''
sudo iotctl ssh-cert
ssh-keygen -L -f ~/.ssh/id_ecdsa_iot-cert.pub | grep -E "Type|Signing CA|Valid|iotadmin"
```

📸 Copy the `ssh-keygen -L` lines. ❓ **Q10.** How long is your SSH certificate valid,
and why so short?

---

## Step 13 — Protect the root key

Your root private key is in `~/root-ca/root_ca.key`. In production it would never touch
this server. Choose one:

- **Recommended:** copy `~/root-ca/` to your computer and then to a USB drive that you
  keep somewhere safe and offline. Check that the copy opens, then remove the key from
  the VM with `sudo shred -u ~/root-ca/root_ca.key`. You only need it again if you ever
  have to re-sign an intermediate.
- Leave it, knowing that in a real deployment this would be a critical finding.

Keep `root_ca.crt` (the public certificate). You need it in Modules 3 and 4.

Finally, shut the VM down and take a second snapshot named **`station-ready`**. Then
start the VM again.

> ⚠️ This snapshot contains your intermediate CA key, SSH CA keys and (unless you removed
> it) the root key. Treat the VM's files and snapshots like the keys themselves: do
> not copy them to cloud storage or share them.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `host is not in FIPS mode` and the script stops | `ALLOW_NON_FIPS_HOST` not set | Add `ALLOW_NON_FIPS_HOST=1` to your config |
| `no admin keys in …` | Wrong `ADMIN_KEYS_DIR`, or the file is not `*.pub` | Use an absolute path; file named `<username>.pub` |
| Image build fails at `sha256sum -c` | Download corrupted or intercepted | Re-run; check proxy settings |
| Locked out of SSH | Your computer is outside `ADMIN_NET` | Use the VM console; set `ADMIN_NET`; re-run the script |
| VM gets a `10.0.2.x` address | Hypervisor network still in NAT mode | Switch the adapter to **Bridged** (Step 0b) and reboot the VM |
| VM has no IP address after switching to bridged | Wrong adapter selected, or Wi-Fi bridging blocked | Bridge to the adapter that is actually connected; try Ethernet |
| VM's IP address changed after a reboot | No DHCP reservation or static address | Do Step 0e, then re-run the setup script |
| Image build fails with "no space left on device" | Root filesystem not extended | Step 0d `lvextend`, then re-run the setup script |
| Container stays `WAITING` | Intermediate not imported yet | Do Steps 9–10 |
| `import-ca` says *does not match the container's intermediate key* | You signed an old CSR (for example from before you rebuilt the VM) | Re-export with `sudo iotctl show-csr` and sign again |
| `mosquitto_sub` exits immediately with a TLS error on 8885 | Wrong certificate paths | Use the files in `~/.iot/` |

---

## Checklist before you move on

- [ ] I can open a **new** SSH session to my server.
- [ ] `sudo iotctl status` shows FIPS OK, mosquitto **running**, registrar **running**.
- [ ] ChaCha20 handshake is refused; TLS 1.3 with AES-GCM works.
- [ ] I have `~/.iot/operator.crt` and `~/.ssh/id_ecdsa_iot-cert.pub`.
- [ ] The VM keeps the same IP address across reboots (DHCP reservation or static).
- [ ] My root key is protected (copied offline and shredded, or knowingly left).
- [ ] Snapshots `clean-install` and `station-ready` exist.
- [ ] My notes contain all 📸 outputs and answers Q0–Q10, checked against [answers.md](answers.md).
