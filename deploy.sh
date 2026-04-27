#!/bin/bash
# =============================================================================
# deploy.sh — OAI 5G Core Network Bootstrap
# Author  : Julio Chilela
# Repo    : https://github.com/<your-username>/oai-cn5g-julio
#
# Usage:
#   git clone https://github.com/<your-username>/oai-cn5g-julio.git
#   cd oai-cn5g-julio
#   sudo ./deploy.sh
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
log()   { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fatal() { echo -e "${RED}[FATAL]${NC} $*"; exit 1; }

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$REPO_DIR/docker-compose-basic-nrf.yaml"
DB_DUMP="$REPO_DIR/database/oai_db_with_subscribers.sql"
SYSTEMD_UNIT="/etc/systemd/system/oai-cn5g.service"

[[ $EUID -ne 0 ]] && fatal "Please run as root: sudo ./deploy.sh"

echo ""
echo -e "${BOLD}================================================${NC}"
echo -e "${BOLD}   OAI 5G Core Network — Auto Deployment        ${NC}"
echo -e "${BOLD}   github.com/<your-username>/oai-cn5g-julio     ${NC}"
echo -e "${BOLD}================================================${NC}"
echo ""

# =============================================================================
# STEP 1 — Install Docker
# =============================================================================
log "Checking Docker..."
if ! command -v docker &>/dev/null; then
    log "Installing Docker..."
    apt-get update -qq
    apt-get install -y -qq ca-certificates curl gnupg lsb-release
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
        | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" \
        > /etc/apt/sources.list.d/docker.list
    apt-get update -qq
    apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-compose-plugin
    ok "Docker installed."
else
    ok "Docker: $(docker --version)"
fi

# Support both old docker-compose and new compose plugin
if command -v docker-compose &>/dev/null; then
    DC="docker-compose"
elif docker compose version &>/dev/null 2>&1; then
    DC="docker compose"
else
    apt-get install -y -qq docker-compose
    DC="docker-compose"
fi
ok "Compose command: $DC"
systemctl enable --now docker

# =============================================================================
# STEP 2 — IP forwarding and NAT
# =============================================================================
log "Configuring IP forwarding and NAT..."
grep -qxF 'net.ipv4.ip_forward=1' /etc/sysctl.conf \
    || echo 'net.ipv4.ip_forward=1' >> /etc/sysctl.conf
sysctl -w net.ipv4.ip_forward=1 >/dev/null

PRIMARY_IF=$(ip route get 8.8.8.8 2>/dev/null \
    | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1)

for IFACE in demo-oai "$PRIMARY_IF"; do
    [[ -z "$IFACE" ]] && continue
    if ! iptables -t nat -C POSTROUTING -s 12.1.1.0/24 -o "$IFACE" -j MASQUERADE 2>/dev/null; then
        iptables -t nat -A POSTROUTING -s 12.1.1.0/24 -o "$IFACE" -j MASQUERADE
        ok "NAT rule added: 12.1.1.0/24 -> $IFACE"
    else
        ok "NAT rule already exists for $IFACE"
    fi
done
iptables -P FORWARD ACCEPT

# Persist iptables
if command -v iptables-save &>/dev/null; then
    mkdir -p /etc/iptables
    iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
fi

# =============================================================================
# STEP 3 — Pull images
# =============================================================================
log "Pulling OAI 5G Core images (this may take a few minutes)..."
cd "$REPO_DIR"
$DC -f "$COMPOSE_FILE" pull
ok "Images pulled."

# =============================================================================
# STEP 4 — Start core
# =============================================================================
log "Starting OAI 5G Core Network..."
$DC -f "$COMPOSE_FILE" up -d
ok "Containers started."

# =============================================================================
# STEP 5 — Wait for MySQL
# =============================================================================
log "Waiting for MySQL..."
RETRIES=40
until docker exec mysql mysqladmin ping -u root -plinux --silent 2>/dev/null; do
    RETRIES=$((RETRIES - 1))
    [[ $RETRIES -eq 0 ]] && fatal "MySQL did not become ready in time."
    echo -n "."
    sleep 3
done
echo ""
ok "MySQL ready."
sleep 5   # allow OAI schema init to complete

# =============================================================================
# STEP 6 — Load subscribers
# =============================================================================
if [[ -f "$DB_DUMP" ]]; then
    log "Loading subscriber database..."
    docker exec -i mysql mysql -u root -plinux oai_db < "$DB_DUMP"
    COUNT=$(docker exec mysql mysql -u root -plinux -D oai_db -sNe \
        "SELECT COUNT(*) FROM AuthenticationSubscription;" 2>/dev/null || echo "?")
    ok "Subscribers loaded: $COUNT in DB."
else
    warn "No database dump at $DB_DUMP — core starts with default (empty) subscribers."
    warn "Run: ./scripts/export-subscribers.sh   after adding UEs to generate it."
fi

# =============================================================================
# STEP 7 — Disable UPF ICMP redirects
# =============================================================================
log "Disabling UPF ICMP redirects..."
sleep 5
docker exec oai-upf sysctl -w net.ipv4.conf.all.send_redirects=0  2>/dev/null || true
docker exec oai-upf sysctl -w net.ipv4.conf.tun0.send_redirects=0 2>/dev/null || true
ok "UPF redirects disabled."

# =============================================================================
# STEP 8 — Install systemd unit
# =============================================================================
log "Installing systemd autostart unit..."
cat > "$SYSTEMD_UNIT" <<EOF
[Unit]
Description=OAI 5G Core Network
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=${REPO_DIR}
ExecStart=/bin/bash -c '${DC} -f ${COMPOSE_FILE} up -d'
ExecStop=/bin/bash -c '${DC} -f ${COMPOSE_FILE} down'
ExecStartPost=/bin/bash -c 'sleep 15 && \
    docker exec -i mysql mysql -u root -plinux oai_db < ${DB_DUMP} 2>/dev/null || true && \
    docker exec oai-upf sysctl -w net.ipv4.conf.all.send_redirects=0 2>/dev/null || true && \
    docker exec oai-upf sysctl -w net.ipv4.conf.tun0.send_redirects=0 2>/dev/null || true'
TimeoutStartSec=180
TimeoutStopSec=60

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable oai-cn5g.service
ok "Systemd unit installed and enabled."

# =============================================================================
# STEP 9 — Health check
# =============================================================================
log "Health check..."
sleep 5

echo ""
echo -e "${BOLD}Container Status:${NC}"
$DC -f "$COMPOSE_FILE" ps

echo ""
echo -e "${BOLD}AMF reachability:${NC}"
ping -c 2 -W 2 192.168.70.138 2>/dev/null \
    && ok "AMF (192.168.70.138) reachable." \
    || warn "AMF not yet reachable — containers may still be initialising."

echo ""
echo -e "${BOLD}Registered subscribers:${NC}"
docker exec mysql mysql -u root -plinux -D oai_db \
    -e "SELECT ueid, authenticationMethod FROM AuthenticationSubscription;" \
    2>/dev/null || warn "Could not query subscriber list yet."

# =============================================================================
# DONE
# =============================================================================
echo ""
echo -e "${GREEN}${BOLD}============================================${NC}"
echo -e "${GREEN}${BOLD}  OAI 5G Core deployed successfully!        ${NC}"
echo -e "${GREEN}${BOLD}============================================${NC}"
echo ""
echo -e "  AMF : ${CYAN}192.168.70.138${NC}"
echo -e "  SMF : ${CYAN}192.168.70.133${NC}"
echo -e "  UPF : ${CYAN}192.168.70.134${NC} (GTP-U)"
echo -e "  UE  : ${CYAN}12.1.1.0/24${NC}"
echo ""
echo -e "  Autostart : ${GREEN}enabled${NC}  (systemctl status oai-cn5g)"
echo -e "  Stop      : ${YELLOW}sudo systemctl stop oai-cn5g${NC}"
echo -e "  Restart   : ${YELLOW}sudo systemctl restart oai-cn5g${NC}"
echo -e "  Logs      : ${YELLOW}docker logs oai-amf -f${NC}"
echo ""
echo -e "  Export current subscribers:"
echo -e "  ${CYAN}./scripts/export-subscribers.sh${NC}"
echo ""
