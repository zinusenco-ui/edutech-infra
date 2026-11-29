#!/usr/bin/env bash
# 10-passerelle.sh — Configuration de gw-01 : interfaces, routage, nftables, relais DHCP
set -Eeuo pipefail
trap 'echo "ERREUR ligne $LINENO" >&2' ERR
[[ $EUID -eq 0 ]] || { echo "Exécuter avec sudo." >&2; exit 1; }
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

echo "==> Interfaces (netplan)"
install -m 600 "$REPO/reseau/netplan/gw-01.yaml" /etc/netplan/60-edutech.yaml
netplan generate
netplan apply

echo "==> Routage IPv4 + durcissement noyau"
cat > /etc/sysctl.d/99-edutech-routage.conf <<'EOF'
net.ipv4.ip_forward = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.log_martians = 1
EOF
sysctl --system > /dev/null

echo "==> Pare-feu nftables (UFW désactivé sur la passerelle)"
ufw disable 2>/dev/null || true
DEBIAN_FRONTEND=noninteractive apt-get install -y nftables isc-dhcp-relay
nft -c -f "$REPO/reseau/nftables/nftables.conf"      # validation avant application
install -m 755 "$REPO/reseau/nftables/nftables.conf" /etc/nftables.conf
systemctl enable nftables
systemctl restart nftables

echo "==> Relais DHCP vers srv-infra"
cat > /etc/default/isc-dhcp-relay <<'EOF'
SERVERS="10.10.20.10"
INTERFACES="ens34 ens35 ens36"
OPTIONS=""
EOF
systemctl enable isc-dhcp-relay
systemctl restart isc-dhcp-relay

nft list ruleset | head -n 40
echo "OK — passerelle configurée."
