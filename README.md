# oai-cn5g-julio

**OAI 5G Core Network — Production-ready deployment with persistent subscribers**

This repository contains a complete, reproducible deployment of the
[OAI-CN5G](https://gitlab.eurecom.fr/oai/cn5g/oai-cn5g-fed) 5G Standalone
core network, with the following modifications over the upstream reference:

| Change | Why |
|--------|-----|
| All DNN `ipv4_subnet` unified to `12.1.1.0/24` | Fixes UPF "Invalid prefix" error that silently blocks PDU sessions |
| MySQL named volume (`oai-mysql-data`) | Subscriber data survives `docker-compose down` and reboots |
| `restart: unless-stopped` on all services | Core comes back automatically after server reboot |
| Subscriber seed SQL pre-loaded | `deploy.sh` loads IMSI 208950000000001 at first boot |
| Single `deploy.sh` bootstrap | One command deploys everything on any Ubuntu machine |

---

## Quick Start

```bash
# On any Ubuntu 20.04 / 22.04 / 24.04 machine:
git clone https://github.com/<your-username>/oai-cn5g-julio.git
cd oai-cn5g-julio
sudo ./deploy.sh
```

That's it. The script will:
1. Install Docker if missing
2. Enable IP forwarding and NAT
3. Pull all OAI container images
4. Start all 9 containers
5. Wait for MySQL to be healthy
6. Load the subscriber database
7. Disable UPF ICMP redirects
8. Install a systemd unit for autostart on boot

---

## Repository Structure

```
oai-cn5g-julio/
├── deploy.sh                          # One-shot bootstrap (run as root)
├── docker-compose-basic-nrf.yaml     # Modified compose with persistent volume
├── conf/
│   └── basic_nrf_config.yaml         # Fixed UPF DNN subnet config
├── database/
│   └── oai_db_with_subscribers.sql   # Pre-loaded subscriber seed
└── scripts/
    └── export-subscribers.sh          # Dump current DB to git-committable SQL
```

---

## Managing Subscribers

### Add a new subscriber
```bash
docker exec -it mysql mysql -u root -plinux -D oai_db
```
Insert into `AuthenticationSubscription` and `SessionManagementSubscriptionData`
(see `database/oai_db_with_subscribers.sql` for the exact schema).

### Commit changes to git so new deployments get them
```bash
sudo ./scripts/export-subscribers.sh
git add database/oai_db_with_subscribers.sql
git commit -m "chore: add subscriber 208950000000002"
git push
```

---

## Service Management

```bash
# Status
sudo systemctl status oai-cn5g

# Stop
sudo systemctl stop oai-cn5g

# Restart
sudo systemctl restart oai-cn5g

# Live AMF logs
docker logs oai-amf -f

# Live UPF logs
docker logs oai-upf -f

# Container health
docker-compose -f docker-compose-basic-nrf.yaml ps
```

---

## Network Map

```
gNB host (192.168.70.129 / demo-oai bridge)
          │ N2 NGAP (SCTP/38412)
          │ N3 GTP-U (UDP/2152)
          ▼
AMF  192.168.70.138
SMF  192.168.70.133  ──N4──▶  UPF 192.168.70.134
UPF  tun0: 12.1.1.129/25
     UE pool: 12.1.1.0/24
NRF  192.168.70.130
MySQL 192.168.70.131  ◀──── oai-mysql-data (persistent volume)
```

---

## PLMN / Radio Parameters

| Parameter | Value |
|-----------|-------|
| MCC | 208 |
| MNC | 95 |
| TAC | 40960 (0xA000) |
| S-NSSAI SST | 1 |
| S-NSSAI SD | 0xFFFFFF |
| DNN | oai |
| UE IP pool | 12.1.1.0/24 |

---

## Tested With

- OAI RAN develop branch tag **2026.w17** (commit `bfb177c38e`)
- USRP B210 on Band n78 (3619.2 MHz), 106 PRBs, numerology 1
- Ubuntu 22.04 + kernel 5.15.0-175-lowlatency (gNB host)
- Ubuntu 24.04 + kernel 6.8.0-110-lowlatency (UE host)
