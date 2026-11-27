# iot-mgmt — FIPS IoT management server (container)

Mosquitto broker, enrollment registrar, X.509 intermediate CA and SSH CA in one
container. All IoT-plane cryptography runs in the OpenSSL FIPS Provider chosen at build time.
Permanent data (keys, CA database, tokens) lives on the trusted host in `/srv/iot/state`.
The host is a **dedicated Ubuntu 24.04 VM**: `host-setup.sh` takes over its firewall,
sshd and chrony configuration, so do not run other services on it.

## Layout
| Path | Purpose |
|---|---|
| `Containerfile` | Two-stage build: validated FIPS provider from source → Ubuntu 24.04 runtime |
| `rootfs/etc/ssl/openssl-fips.cnf` | FIPS-only OpenSSL config (default provider never loaded) |
| `rootfs/usr/local/sbin/iot-entrypoint` | FIPS power-up, first-start key generation, supervision |
| `rootfs/usr/local/sbin/iotctl` | Container-side operations |
| `rootfs/usr/local/sbin/offline-root` | Root CA ceremony, run from the same image on the offline machine |
| `rootfs/usr/local/lib/iot/registrar.py` | Enrollment (HMAC token proof) and renewal |
| `rootfs/usr/local/lib/iot/sshcert.py` | OpenSSH certificates signed through the FIPS provider |
| `host/host-setup.sh` | Host hardening, image build, Quadlet unit, admin accounts |
| `host/iotctl` | Admin wrapper: `sudo iotctl ...` |

## Deploy
```
cp host/iot-host.conf.example iot-host.conf    # edit
mkdir admin-keys && cp alice.pub admin-keys/   # ssh-keygen -t ecdsa -b 384
sudo ./host/host-setup.sh -c iot-host.conf
sudo iotctl show-csr > intermediate.csr        # sign offline (see script output)
sudo iotctl import-ca root_ca.crt intermediate.crt
sudo iotctl fips-status
```

## Day to day
```
sudo iotctl provision dev-3f9a2c01   # bundle -> ~/iot-bundles/dev-3f9a2c01
sudo iotctl pending ; sudo iotctl approve dev-3f9a2c01
sudo iotctl list | status | revoke <id> | gen-crl
sudo iotctl ssh-cert                 # 8h cert for ~/.ssh/id_ecdsa_iot.pub
sudo iotctl add-operator             # MQTT operator cert in ~/.iot/
sudo iotctl known-hosts              # @cert-authority line for device host certs
```

## Changing the FIPS module
Edit the four `FIPS_*` values in `iot-host.conf` and re-run `host-setup.sh`.
The image is rebuilt and the unit re-pointed; `/srv/iot/state` is untouched.
The container refuses to start if the active provider version differs from the
pinned one, if `fips.so` differs from its build-time hash, or if self-tests fail.

## Devices
The device side lives in `../device/` (`iot-firstboot.sh` and its systemd units).
Enrollment connects over TLS to 8884 and proves the one-time token with
HMAC-SHA-256; the token is never transmitted. Device SSH host keys are ECDSA P-256.
