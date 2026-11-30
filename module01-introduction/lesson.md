# Module 1 Lesson — Welcome to Secure IoT Device Management

> **Goal for this module:** understand *why* IoT devices need to be managed, learn the
> security ideas we will use all course, and see the big picture of the system you
> are going to build.

---

## 1. What we are building (and why it matters)

Over four self-paced modules you will build a small but **real** IoT management system
in your own home lab:

| Module | Lesson | Lab |
|--------|--------|-----|
| 1 | Concepts and architecture (this document) | Reading and research with online references |
| 2 | The management platform and its workflows | Create an Ubuntu 24.04 Server VM and build the management station on it |
| 3 | Building the IoT device on a Raspberry Pi 4 | Prepare a Pi 4 and turn it into a reusable "golden image" |
| 4 | First-time registration, step by step | Clone the image and register a new device |

At the end of Module 4 you will have:

- A **management station**: an Ubuntu 24.04 Server virtual machine (VM) that you create
  on your own computer, running a hardened container that acts as the "headquarters"
  for your devices.
- A **Raspberry Pi 4 IoT device** that proves who it is with a certificate, talks
  only over encrypted connections, and can be managed remotely.
- A **golden image** you can copy onto as many SD cards as you like, where every copy
  still ends up with its *own* unique identity.

The same ideas are used by companies managing thousands of smart meters, medical
devices, factory sensors, and traffic cameras. The tools are different sizes; the
principles are identical.

### How this self-study course works

| Habit | Why |
|-------|-----|
| **Work in order.** Each module's lab builds on the previous one. | Module 4 needs the server from Module 2 and the image from Module 3 |
| **Read the lesson, then do the lab.** | The lab assumes you know *why* each step exists |
| **Keep a lab notebook** (one markdown file per module, for example `module02-notes.md`). Paste every output marked 📸 and write your answer to every ❓ question. | When something breaks in Module 4, your Module 2 notes are how you find out what changed |
| **Answer first, then check.** Each module folder has an `answers.md`. | Explaining something in your own words is how you find the gaps in your understanding |
| **Take VM snapshots** at the points the labs suggest. | A bad firewall rule or a typo costs you a snapshot restore, not an evening |

There is no deadline. A comfortable pace is one module per week, but go as fast or as
slowly as you like.

### Your home lab

Everything runs on your own equipment, on your ordinary home network:

```mermaid
flowchart LR
  NET(("Internet")) --- R["Home router<br/>DHCP, e.g. 192.168.1.1"]
  subgraph PC["Your computer (runs the hypervisor)"]
    YOU["You: terminal, SSH"]
    VM["Ubuntu 24.04 Server VM<br/>management station<br/>bridged network, e.g. 192.168.1.50"]
  end
  R ---|"Ethernet or Wi-Fi"| PC
  R ---|"Ethernet cable"| PI["Raspberry Pi 4<br/>IoT device"]
```

- The VM uses **bridged networking**, so it gets its own address on your home network,
  just like a real server would. The Pi can reach it directly.
- The Pi connects with its **Ethernet port** to your router (or a switch plugged into
  the router). We do not use Wi-Fi on the Pi in this course.
- You are the administrator. You will SSH from your computer into the VM, and (before
  it registers) into the Pi.

---

## 2. What is IoT, and why "management"?

**IoT (Internet of Things)** means ordinary objects with a small computer and a network
connection: thermostats, door locks, cameras, sensors, vending machines, tractors.

One device is easy. Imagine a city water utility with **2,000** pressure sensors:

- How do you know which sensors exist, and where? *(inventory)*
- How does the server know a message really came from sensor #1417 and not from an
  attacker's laptop? *(identity)*
- How do you send a command to just one sensor, or to all of them? *(control)*
- How do you get into one remotely to fix it, without leaving a door open for
  everyone else? *(secure remote access)*
- What happens when a sensor is stolen? *(revocation)*
- What happens when it is replaced or thrown away? *(retirement)*

Doing all of that safely and repeatably is **IoT device management**.

### The device lifecycle

Every managed device goes through the same life story. Memorize this picture; we will
come back to it in every module.

```mermaid
flowchart LR
  P["PROVISION<br/>prepare the device and<br/>a one-time secret"] --> G["REGISTER<br/>prove who it is and get<br/>an identity (certificate)"]
  G --> O["OPERATE<br/>send data,<br/>receive commands"]
  O --> N["RENEW<br/>get a fresh certificate<br/>before the old one expires"]
  N -->|back to| O
  O --> X["RETIRE / REVOKE<br/>remove its access<br/>(stolen? broken? replaced?)"]
```

| Stage | In our system | Module |
|-------|---------------|------|
| Provision | Golden image plus a one-time "bundle" for each device | 3, 4 |
| Register | The first-boot script trades a one-time token for a certificate | 4 |
| Operate | The device talks to the broker over mutual TLS | 4 and later |
| Renew | The device requests a new certificate before 90 days run out | later |
| Revoke | An admin runs `iotctl revoke`; the device is locked out | later |

---

## 3. Security ideas you need

### 3.1 The three questions every system asks

1. **Identification:** "Who do you *claim* to be?" (a name, like `dev-4a7c19e2`)
2. **Authentication:** "*Prove* it." (show something only the real device could have)
3. **Authorization:** "Now that I know who you are, *what are you allowed to do*?"

A username and password is the everyday example. Our devices will use something much
stronger than passwords: **private keys and certificates**.

### 3.2 Secrets and why they leak

A secret that is copied is no longer a secret. Common IoT mistakes:

- The same default password on every device (the 2016 *Mirai* botnet took over hundreds
  of thousands of cameras and routers this way).
- A secret key baked into the software image, so everyone who has the image has the key.
- Secrets sent over the network in plain text.

**Our rule:** each device creates its **own** private key the first time it boots, and
that key **never leaves the device**. Nobody, not even the administrator, ever sees it.

---

## 4. The cryptography toolbox (no math required)

You do not need to understand the math, but you *do* need to know what each tool is for.

| Tool | Everyday analogy | What it gives us | In our project |
|------|------------------|------------------|----------------|
| **Hash** (SHA-256) | A fingerprint | Detects any change to data | Checking that the FIPS module file is untouched |
| **Random number generator** | Rolling perfect dice | Unpredictable keys, tokens, serial numbers | Every key and token |
| **Symmetric encryption** (AES) | One key that locks *and* unlocks a box | Fast secrecy | Protecting data inside TLS |
| **HMAC** | A secret handshake | Proves you know a shared secret *without saying it* | Proving the one-time enrollment token |
| **Key pair** (EC P-256) | A padlock you hand out (public key) plus the only key that opens it (private key) | Identity | Every device, the broker, the CAs |
| **Digital signature** | A wax seal only you can make, anyone can check | Proof of who created something and that it was not changed | Certificates, CSRs |

> **Remember:** the *public* key can be shared with the whole world. The *private* key
> must never be shared. If someone copies your private key, they **become** you.

---

## 5. Certificates and PKI: a chain of trust

A **certificate** is a small file that says, in effect:

> "The public key in this file belongs to **dev-4a7c19e2**. Signed, *the IoT Intermediate CA*."

A **Certificate Authority (CA)** is the trusted signer, like a government office that
issues ID cards. **PKI** (Public Key Infrastructure) is the whole system of CAs,
certificates, and rules.

### How a device gets a certificate

```mermaid
sequenceDiagram
  participant D as Device
  participant CA as Certificate Authority
  Note over D: ① Make a key pair<br/>(private key stays here)
  Note over D: ② Build a CSR = public key + name,<br/>signed with the private key
  D->>CA: CSR
  Note over CA: ③ Check the CSR and the device<br/>④ Sign a certificate
  CA->>D: Certificate
  Note over D: ⑤ Install the certificate
```

A **CSR (Certificate Signing Request)** is safe to send because it contains no secrets.
Its signature proves the sender really holds the matching private key.

### Our chain of trust

```mermaid
flowchart TD
  ROOT["IoT Root CA<br/>kept OFFLINE (not connected to any network)"]
  INT["IoT Intermediate CA<br/>lives in the management container"]
  ROOT -->|signs| INT
  INT --> B[broker]
  INT --> REG[registrar]
  INT --> DEV[device and operator certificates]
```

Why two levels? If the management server is ever compromised, we revoke the
**intermediate** and make a new one. The root stays safe, so devices that trust the root
keep working.

### When trust must end

- **Expiry:** our device certificates last **90 days**. A stolen certificate is useless
  after that.
- **Revocation:** an admin can cancel a certificate early. The CA publishes a
  **CRL (Certificate Revocation List)**, and the broker refuses anything on it.

---

## 6. TLS and mutual TLS

**TLS** is the encryption behind the padlock in your web browser. It gives three things:

1. **Encryption:** eavesdroppers see gibberish.
2. **Integrity:** tampering is detected.
3. **Server authentication:** the server proves its identity with a certificate.

Normal websites check only the *server*. In **mutual TLS (mTLS)**, *both* sides show a
certificate. Our broker uses mTLS, so it knows exactly which device is connected, with
no passwords involved.

---

## 7. MQTT: how IoT devices talk

**MQTT** is a lightweight messaging protocol designed for small devices on unreliable
networks. It uses **publish/subscribe** through a central **broker**:

```mermaid
flowchart LR
  S[sensor] -->|"publish devices/dev-4a7c19e2/telemetry"| B["BROKER<br/>(Mosquitto)"]
  B --> D["dashboard<br/>(subscribed)"]
```

| Term | Meaning |
|------|---------|
| **Broker** | The post office in the middle. We use *Eclipse Mosquitto*. |
| **Topic** | An address, such as `devices/dev-4a7c19e2/status`. `+` matches one level, `#` matches the rest. |
| **Publish / Subscribe** | Send to a topic / ask to receive a topic. |
| **QoS** | Delivery guarantee: 0 = at most once, 1 = at least once, 2 = exactly once. |
| **Retained message** | The broker keeps the last message on a topic and hands it to new subscribers. |
| **ACL** | Access Control List: which client may read or write which topic. |

In our system the ACL makes sure **a device can only publish and read its own topics**.
`dev-4a7c19e2` cannot read or fake messages for `dev-0000beef`.

---

## 8. FIPS 140: trustworthy cryptography

Writing crypto code is easy; writing *correct* crypto code is very hard. The U.S. and
Canadian governments run the **Cryptographic Module Validation Program (CMVP)**, which
tests crypto software and hardware against the **FIPS 140** standard. A product that
passes gets a numbered **certificate**.

Key ideas:

- **Module:** the exact piece of software or hardware that was tested (for us, the
  *OpenSSL FIPS Provider*, a single file named `fips.so`).
- **Approved algorithms:** only tested, approved algorithms may be used (AES, SHA-256,
  ECDSA P-256...). Old or untested ones (MD5, for example) are refused.
- **Self-tests:** the module checks itself every time it starts. If anything is wrong,
  it refuses to work. This is called *failing closed*.
- **Security Policy:** a rulebook that says exactly how the module must be built and
  used. If you do not follow it, you are not compliant.

### FIPS 140-2 vs FIPS 140-3

| | FIPS 140-2 | FIPS 140-3 |
|---|---|---|
| Status today | **Historical** since **21 September 2026**. Allowed only for *existing* systems | **Current**. Required for *new* systems |
| Our module | OpenSSL FIPS Provider **3.0.9** (certificate #4282) | OpenSSL FIPS Provider **3.1.2** (certificate #4985) |
| Where we use it | Raspberry Pi 4 devices (your home lab) | The management station |

**Our plan:** the management station runs FIPS 140-3 from day one. The Raspberry Pi 4
devices use the FIPS 140-2 module so you can learn the full process on affordable hardware.
When we add **Raspberry Pi 5** devices, they will use the 140-3 module. The switch is
literally a different version number in the build, and the rest of the system does not
change.

> **Honesty note:** a Raspberry Pi is not a certified device. It has no validated
> hardware for storing keys and no validated randomness source. We are learning the
> *process* of FIPS-compliant design on affordable hardware. Real deployments add
> validated hardware.

---

## 9. High-level architecture

```mermaid
flowchart TB
  ROOT["Offline Root CA<br/>(air-gapped)"]
  ADMIN["Administrator<br/>(you)"]
  subgraph HOST["MANAGEMENT STATION (Ubuntu 24.04 Server VM, trusted)"]
    STATE[("/srv/iot/state<br/>keys, CA database, tokens<br/>(stored on the VM's disk)")]
    subgraph CTR["iot-mgmt CONTAINER (FIPS 140-3 OpenSSL only)"]
      MQ["Mosquitto broker<br/>:8884 enrollment (TLS)<br/>:8883 devices (mutual TLS)<br/>:8885 local admin (mTLS)"]
      REG["Registrar<br/>checks requests, issues certs"]
      ICA["Intermediate CA<br/>signs certificates"]
      SSHCA["SSH CA<br/>signs short-lived SSH certificates"]
      MQ ~~~ REG
      ICA ~~~ SSHCA
    end
    CTR --> STATE
  end
  ROOT <-->|USB only| HOST
  ADMIN -->|"SSH, then sudo iotctl"| HOST
  PI1["Raspberry Pi 4<br/>FIPS 140-2 module"] -->|MQTT over TLS only| MQ
  PI2["Raspberry Pi 4<br/>FIPS 140-2 module"] -->|MQTT over TLS only| MQ
  PI3["Raspberry Pi 5<br/>(future, FIPS 140-3)"] -.->|MQTT over TLS only| MQ
```

**Design principles you can spot in the picture:**

1. **Least privilege:** each part can do only its own job (devices only their own
   topics; the container cannot write its own software).
2. **Defense in depth:** firewall, then TLS, then certificates, then ACLs, then approval.
   An attacker must beat every layer.
3. **No shared secrets:** every device has its own key; tokens work once and expire.
4. **Short lifetimes:** 90-day device certificates, 8-hour admin SSH certificates.
5. **Fail closed:** if a FIPS self-test fails, the software refuses to run.
6. **Human in the loop:** a new device is not trusted until an operator approves it.

---

## 10. What could go wrong? (threats we design against)

| Threat | Example | Our defense |
|--------|---------|-------------|
| Eavesdropping | Someone sniffs the Wi-Fi | Everything is TLS-encrypted |
| Impersonating the server | A fake broker on the network | Devices verify the broker's certificate against the root CA |
| Impersonating a device | An attacker pretends to be `dev-4a7c19e2` | Mutual TLS: only the holder of that device's private key can connect |
| Stolen SD card before first boot | Someone steals a prepared card | The token works once, expires in 7 days, *and* an operator must approve |
| Stolen device after registration | Someone takes the Pi | Admin revokes the certificate; the broker refuses it |
| Replaying old messages | Re-sending a captured enrollment request | Timestamp check plus single-use token |
| Weak or broken crypto | Old algorithms | FIPS-only configuration refuses non-approved algorithms |

---

## 11. Vocabulary checklist

Make sure you can explain each of these in one sentence before Module 2:

`IoT` · `device lifecycle` · `provisioning` · `identity` · `authentication` ·
`authorization` · `hash` · `HMAC` · `public key` · `private key` · `digital signature` ·
`certificate` · `CSR` · `CA` · `root CA` · `intermediate CA` · `CRL` · `TLS` ·
`mutual TLS` · `MQTT` · `broker` · `topic` · `QoS` · `retained message` · `ACL` ·
`FIPS 140` · `CMVP` · `cryptographic module` · `self-test` · `fail closed`

---

## 12. Next module

We open up the management platform: what runs inside the container, where the data
lives, and the step-by-step workflows (bootstrap, provision, register, renew, revoke).
In the lab you will **create your Ubuntu 24.04 Server VM** and build the management
station on it yourself.
