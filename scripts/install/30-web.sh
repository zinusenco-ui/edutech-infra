#!/usr/bin/env bash
# 30-web.sh — srv-web : Docker Compose, Nginx TLS, monitoring, client SSSD, sauvegardes, UFW
# Usage : sudo SSSD_BIND_PASS='...' bash 30-web.sh
set -Eeuo pipefail
trap 'echo "ERREUR ligne $LINENO" >&2' ERR
[[ $EUID -eq 0 ]] || { echo "Exécuter avec sudo." >&2; exit 1; }
: "${SSSD_BIND_PASS:?Définir SSSD_BIND_PASS}"

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_DIR="$REPO/docker"

[[ -f "$COMPOSE_DIR/.env" ]] || { echo "Créer d'abord docker/.env (cp .env.example .env)" >&2; exit 1; }
for f in ca.crt edutech.crt edutech.key; do
  [[ -f "$REPO/pki/out/$f" ]] || { echo "pki/out/$f manquant (copier depuis srv-infra)" >&2; exit 1; }
done

echo "==> Interface (réservation DHCP)"
install -m 600 "$REPO/reseau/netplan/client-dhcp.yaml" /etc/netplan/60-edutech.yaml
netplan apply

echo "==> Paquets"
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  docker.io docker-compose-v2 ufw gnupg \
  sssd sssd-ldap libnss-sss libpam-sss
systemctl enable --now docker

echo "==> Client SSSD (authentification LDAP)"
install -m 600 "$REPO/identite/sssd/sssd.conf" /etc/sssd/sssd.conf
sed -i "s|__SSSD_BIND_PASS__|$SSSD_BIND_PASS|" /etc/sssd/sssd.conf
pam-auth-update --enable mkhomedir
systemctl restart sssd

echo "==> Certificats Nginx"
install -m 644 "$REPO/pki/out/edutech.crt" "$COMPOSE_DIR/nginx/certs/edutech.crt"
install -m 600 "$REPO/pki/out/edutech.key" "$COMPOSE_DIR/nginx/certs/edutech.key"
chmod 600 "$COMPOSE_DIR/.env"

echo "==> Démarrage de la pile"
cd "$COMPOSE_DIR"
docker compose config -q                     # validation de la syntaxe
docker compose up -d --build
sleep 15
docker compose ps

echo "==> Sauvegardes planifiées"
if [[ ! -s /root/.edutech-backup.pass ]]; then
  openssl rand -base64 32 > /root/.edutech-backup.pass
  chmod 600 /root/.edutech-backup.pass
  echo "   Phrase de passe générée : /root/.edutech-backup.pass (à conserver hors serveur !)"
fi
chmod 750 "$REPO"/scripts/*.sh
install -m 644 "$REPO/scripts/cron/edutech"     /etc/cron.d/edutech
install -m 644 "$REPO/scripts/logrotate/edutech" /etc/logrotate.d/edutech

bash "$REPO/reseau/ufw/ufw.sh" web

echo "==> Tests"
curl -sk -o /dev/null -w "Portail HTTPS : %{http_code}\n" --resolve portail.edutech.local:443:127.0.0.1 https://portail.edutech.local/
curl -sk --resolve portail.edutech.local:443:127.0.0.1 https://portail.edutech.local/api/sante; echo
echo "OK — srv-web opérationnel."
