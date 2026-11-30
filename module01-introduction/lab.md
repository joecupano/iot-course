# Module 1 Lab — Research and Reinforcement

> **Type:** reading and research (no equipment needed)
> **Time:** about 2 hours
> **Keep:** your answers to the *Guided questions* and the *Reflection* (Part F) in your
> lab notebook, `module01-notes.md`.
> **Check:** [answers.md](answers.md), *after* you have written your own answers.

In this module you build the background knowledge that the rest of the course depends on.
For each topic, read or watch the resources, then answer the guided questions **in your
own words**. Copying sentences from the sources does not help you. Explaining things is
how you find out whether you really understand them.

> **Note:** resource 4 in Part B contains some mild informal language. If you prefer,
> skip it and use resources 1–3 for that topic.

While you read, it is a good time to check the equipment list in the
[course README](../README.md#equipment). You need the computer and the Raspberry Pi
from Module 2 onwards.

---

## Part A — IoT and why it needs security

| # | Resource | What to focus on |
|---|----------|------------------|
| 1 | OWASP Internet of Things Project — <https://owasp.org/www-project-internet-of-things/> | The IoT "Top 10" list of common weaknesses |
| 2 | Cloudflare Learning: *What is the Mirai botnet?* — <https://www.cloudflare.com/learning/ddos/glossary/mirai-botnet/> | How default passwords turned IoT devices into weapons |
| 3 | NIST IR 8259A, *IoT Device Cybersecurity Capability Core Baseline* — <https://csrc.nist.gov/pubs/ir/8259/a/final> | Skim the six capabilities (device identification, configuration, data protection, access control, software update, state awareness) |

**Guided questions**

1. Pick **three** items from the OWASP IoT Top 10. For each, give a real-world example
   and name the part of our architecture (Module 1 lesson, section 9) that defends against it.
2. In your own words, why did Mirai succeed? Which of our design principles would have
   stopped it?
3. NIST IR 8259A lists six device cybersecurity capabilities. Match each one to
   something our system will do (for example, "Device identification → each Pi gets a
   unique certificate with its device ID").

---

## Part B — Cryptography, certificates, and TLS

| # | Resource | What to focus on |
|---|----------|------------------|
| 1 | Cloudflare: *What happens in a TLS handshake?* — <https://www.cloudflare.com/learning/ssl/what-happens-in-a-tls-handshake/> | The steps, and where certificates are checked |
| 2 | Cloudflare: *What is an SSL certificate?* — <https://www.cloudflare.com/learning/ssl/what-is-an-ssl-certificate/> | What is inside a certificate and who signs it |
| 3 | Cloudflare: *What is mutual TLS (mTLS)?* — <https://www.cloudflare.com/learning/access-management/what-is-mutual-tls/> | How mTLS differs from normal TLS, and why IoT uses it |
| 4 | Smallstep: *Everything you should know about certificates and PKI but are too afraid to ask* — <https://smallstep.com/blog/everything-pki/> | Read the sections on public-key cryptography, certificates, CSRs, and certificate chains. **This one is long; you do not need to finish it.** |

**Guided questions**

4. Explain the difference between a **public key** and a **private key** using an
   analogy that is *not* the padlock analogy from the lesson.
5. What does a **CSR** contain? Why is it safe to send a CSR over the network?
6. Draw (as a Mermaid diagram, ASCII art, or on paper and photographed) the chain of trust from our
   lesson: root → intermediate → device. Label which one is kept offline and why.
7. In normal TLS, which side proves its identity? In mutual TLS? Why is mutual TLS
   better than a password for 2,000 sensors?
8. Our device certificates expire after 90 days. Give one advantage and one
   disadvantage of short certificate lifetimes.

---

## Part C — MQTT and the broker

| # | Resource | What to focus on |
|---|----------|------------------|
| 1 | MQTT.org — <https://mqtt.org/> | What MQTT is and where it is used |
| 2 | HiveMQ *MQTT Essentials, Part 1: Introducing MQTT* — <https://www.hivemq.com/blog/mqtt-essentials-part-1-introducing-mqtt/> (continue into the following parts on publish/subscribe, topics, QoS and retained messages if you have time) | Publish/subscribe, topics, wildcards, QoS, retained messages |
| 3 | Eclipse Mosquitto documentation — <https://mosquitto.org/documentation/> and the configuration manual <https://mosquitto.org/man/mosquitto-conf-5.html> | Search the manual for `listener`, `require_certificate`, `use_identity_as_username`, `acl_file` |

**Guided questions**

9. Explain publish/subscribe to a younger sibling in three sentences.
10. Given these topics, which does the subscription `devices/+/status` match?
    (a) `devices/dev-4a7c19e2/status` (b) `devices/dev-4a7c19e2/telemetry`
    (c) `devices/status` (d) `devices/dev-0000beef/status`
11. What is a **retained** message? Our registrar uses one when it sends a device its
    certificate. Why might that be useful if the device's network connection drops?
12. In the Mosquitto manual, what does `use_identity_as_username true` do? Why is that
    powerful when combined with an ACL rule such as `pattern write devices/%u/status`?

---

## Part D — FIPS 140 and validated cryptography

| # | Resource | What to focus on |
|---|----------|------------------|
| 1 | NIST Cryptographic Module Validation Program — <https://csrc.nist.gov/projects/cryptographic-module-validation-program> | What the CMVP does; the transition timeline |
| 2 | NIST FIPS 140-3 Transition Effort — <https://csrc.nist.gov/Projects/fips-140-3-transition-effort> | Key dates in the move from FIPS 140-2 to 140-3 |
| 3 | OpenSSL: *CVEs and the FIPS provider* — <https://openssl-library.org/news/fips-cve/index.html> | Which OpenSSL FIPS provider versions hold which certificates |
| 4 | CMVP Certificate #4985 (OpenSSL FIPS Provider 3.1.2, FIPS 140-3) — <https://csrc.nist.gov/projects/cryptographic-module-validation-program/certificate/4985> | Status, sunset date, and the link to the *Security Policy* |
| 5 | CMVP Certificate #4282 (OpenSSL FIPS Provider 3.0.8/3.0.9, FIPS 140-2) — <https://csrc.nist.gov/projects/cryptographic-module-validation-program/certificate/4282> | Compare its status with #4985 |
| 6 | OpenSSL FIPS documentation — <https://docs.openssl.org/3.0/fips/> | How OpenSSL 3 packages its FIPS module as a "provider" |

**Guided questions**

13. What is a "cryptographic module", and what is the module in our project?
14. What does it mean that FIPS 140-2 certificates are on the **Historical** list? Who
    may still use a Historical module?
15. Open certificate #4985. What is its **sunset date**? What is the overall security
    level? Find the link to the Security Policy. Why would you have to follow it?
16. Our Raspberry Pi 4 devices use the 140-2 module and our management station uses the
    140-3 module. Explain why that is acceptable for a home learning lab but would need to
    change for a new government deployment.

---

## Part E — The tools we will use (preview for Modules 2–4)

Skim these; you will use them soon.

| Resource | Why |
|----------|-----|
| Raspberry Pi OS documentation — <https://www.raspberrypi.com/documentation/computers/os.html> | The device operating system (Module 3) |
| Raspberry Pi processors — <https://www.raspberrypi.com/documentation/computers/processors.html> | What is inside a Pi 4 (BCM2711) versus a Pi 5 (BCM2712) |
| Raspberry Pi security architecture — <https://www.raspberrypi.com/documentation/security/security-architecture.html> | Secure boot and disk encryption on Pi hardware |
| Podman documentation — <https://docs.podman.io/en/latest/> | The container engine for the management station (Module 2) |
| Podman Quadlet (systemd units for containers) — <https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html> | How our container starts automatically at boot |
| OpenSSH certificate format — <https://github.com/openssh/openssh-portable/blob/master/PROTOCOL.certkeys> | How SSH certificates work (used for admin access) |

**Guided question**

17. From the Raspberry Pi processors page, find one hardware difference between the Pi 4
    and the Pi 5 that matters for cryptography. *(Hint: look for "cryptography extensions".)*

---

## Part F — Reflection (half a page)

Answer in a short paragraph each:

- What was the most surprising thing you learned this module?
- Which concept feels least clear right now? Write one specific question, and check
  whether Module 2 answers it.
- If you were in charge of 2,000 IoT devices for a hospital, which **one** security
  principle from the lesson would you never compromise on, and why?

---

## Self-check quiz (answer without looking, then check yourself)

1. Which key must never leave the device?
2. What does a CA do?
3. What port do our devices use for *first-time* enrollment, and which for normal operation?
4. What does an MQTT ACL control?
5. What happens if a FIPS self-test fails?
6. Why is the root CA kept offline?
7. What is the difference between an expired certificate and a revoked one?

<details>
<summary>Answer key (open only after trying!)</summary>

1. The device's **private key**.
2. It **signs certificates**, vouching that a public key belongs to a named identity.
3. **8884** for enrollment (TLS, one-time token); **8883** for operation (mutual TLS).
4. Which client may **publish (write)** or **subscribe (read)** which topics.
5. The module **refuses to work** (fails closed), and our software refuses to start.
6. If the server is compromised, the root key is safe. A new intermediate can be issued
   without rebuilding trust on every device.
7. An **expired** certificate reached its end date naturally; a **revoked** one was
   cancelled early (for example, the device was stolen) and appears on the CRL.

</details>
