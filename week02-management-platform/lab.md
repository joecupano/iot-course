# Week 2 Lab — Build the IoT Management Station

> **Goal:** turn your dedicated Ubuntu 24.04 virtual machine (VM) into a working, FIPS 140-3
> management station: hardened host, running container, your own certificate
> authority, and admin credentials.
> **Time:** 2–3 hours (about 15 minutes of that is the image compiling the FIPS module)
> **Deliverable:** `week02-<yourname>.md` containing the outputs marked 📸 and your
> answers to the ❓ questions.

---

## Before you start: lab safety ⚠️

This lab **changes how SSH works on your server**. Do these three things first:

1. **Keep two SSH sessions open** the whole time. Do all the work in one. Do not close
   the other until you have proven you can log in again at Step 7.
2. **Know your console.** Ask your teacher how to reach your server's console (virtual
   machine console, iDRAC/iLO, or keyboard and monitor) in case you lock yourself out.
3. Read each step completely **before** typing the commands.

### What you need

| Item | How to check |
|------|--------------|
| Ubuntu 24.04 VM, dedicated to you and running nothing else, with `sudo` | `lsb_release -d` shows 24.04; `sudo -v` works |
| The course files (`iot-course.tar.gz`) from your teacher | — |
| An SSH key pair on your workstation | `ls ~/.ssh/*.pub` on your laptop |
| Internet access from the server (to download packages and the OpenSSL source) | `curl -sI https://github.com \| head -1` |

---

## Step 1 — Get the course files onto the server

From your **workstation**:

```bash
scp iot-course.tar.gz <you>@<server-ip>:~
```

On the **server**:

```bash
cd ~
tar xzf iot-course.tar.gz
ls iot-course
```

You should see `device/`, `platform/`, and the `week0X-*` folders.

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
that safe in our design? *(Hint: lecture section 5.)*

❓ **Q4.** In the ACL template, what does `pattern write devices/%u/status` allow?

---

## Step 3 — Learn your network

```bash
ip -4 -brief addr
echo "I am connected from: ${SSH_CLIENT%% *}"
```

📸 Record: the interface name (for example `eth0` or `ens18`), the server IP with its
prefix (for example `10.20.5.31/24`), and your workstation's IP.

Most classroom VMs have **one** virtual network card, so the same interface is both the
"admin side" and the "IoT side". That is fine for this lab.

> ⚠️ **Lockout check:** the firewall will allow SSH **only from the server's own subnet**
> unless you say otherwise. If your workstation IP is **not** inside the server's subnet
> (for example the server is `10.20.5.31/24` but you connect from `10.40.2.17`), you
> **must** set `ADMIN_NET` in Step 5 to a range that includes your workstation (ask your
> teacher for the classroom range). Likewise `IOT_NET` must include the address your
> Raspberry Pi will get in Week 4.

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
BROKER_FQDN=mgmt-<yourname>.iot.lab
IOT_IF=eth0
ADMIN_IF=eth0
ADMIN_KEYS_DIR=/home/<yourname>/admin-keys
ALLOW_NON_FIPS_HOST=1          # classroom server is not in FIPS mode
CHRONY_LOCAL_FALLBACK=1        # keep serving time to the Pis even if outside NTP is blocked
# ADMIN_NET=...                # ONLY if the Step 3 lockout check says so
# IOT_NET=...                  # ONLY if your Pis are on a different subnet
```

Leave the `FIPS_*` lines at their defaults (FIPS 140-3, provider 3.1.2, certificate #4985).

❓ **Q6.** What does `ALLOW_NON_FIPS_HOST=1` allow, and why would it be **wrong** in a
real government deployment? *(Lecture section 9.)*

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

📸 Copy the last 15 lines of output into your report.

❓ **Q7.** Find the line `SSH will be accepted ONLY from …`. Is your workstation inside
that range?

---

## Step 7 — Prove you can still log in

In a **new** terminal on your workstation (keep the old sessions open!):

```bash
ssh <you>@<server-ip>
```

✅ If it works, you can relax. ❌ If it fails, **do not close your existing sessions.**
Check `sudo nft list ruleset` and `sudo sshd -T | grep -i -e listen -e allowgroups`, or
ask your teacher.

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

In production this happens on a separate, air-gapped computer. In class we run the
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
IP=<your-server-ip>; FQDN=mgmt-<yourname>.iot.lab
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

Your server does not know the name `mgmt-<yourname>.iot.lab` yet, so add it first:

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

**12b. SSH certificate for device access (used in later weeks)**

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
this server. Do one of the following (ask your teacher which):

- Copy `~/root-ca/` to a USB drive the teacher collects, then
  `sudo shred -u ~/root-ca/root_ca.key`, **or**
- Leave it, knowing that in a real deployment this would be a critical finding.

Keep `root_ca.crt` (the public certificate). You need it in Weeks 3 and 4.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `host is not in FIPS mode` and the script stops | `ALLOW_NON_FIPS_HOST` not set | Add `ALLOW_NON_FIPS_HOST=1` to your config |
| `no admin keys in …` | Wrong `ADMIN_KEYS_DIR`, or the file is not `*.pub` | Use an absolute path; file named `<username>.pub` |
| Image build fails at `sha256sum -c` | Download corrupted or intercepted | Re-run; check proxy settings |
| Locked out of SSH | Workstation outside `ADMIN_NET` | Use the console; set `ADMIN_NET`; re-run the script |
| Container stays `WAITING` | Intermediate not imported yet | Do Steps 9–10 |
| `import-ca` says *does not match the container's intermediate key* | You signed an old or another student's CSR | Re-export with `sudo iotctl show-csr` and sign again |
| `mosquitto_sub` exits immediately with a TLS error on 8885 | Wrong certificate paths | Use the files in `~/.iot/` |

---

## Checklist before you leave

- [ ] I can open a **new** SSH session to my server.
- [ ] `sudo iotctl status` shows FIPS OK, mosquitto **running**, registrar **running**.
- [ ] ChaCha20 handshake is refused; TLS 1.3 with AES-GCM works.
- [ ] I have `~/.iot/operator.crt` and `~/.ssh/id_ecdsa_iot-cert.pub`.
- [ ] My root key is protected as instructed.
- [ ] My report contains all 📸 outputs and answers Q1–Q10.
