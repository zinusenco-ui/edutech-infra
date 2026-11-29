#!/usr/bin/env bash
# 00-commun.sh — Durcissement commun à TOUTES les VM (gw-01, bastion, srv-infra, srv-web)
# Prérequis : votre clé publique Ed25519 déjà copiée (ssh-copy-id -i ~/.ssh/id_ed25519_edutech.pub admin@hote)
set -Eeuo pipefail
trap 'echo "ERREUR ligne $LINENO" >&2' ERR
[[ $EUID -eq 0 ]] || { echo "Exécuter avec sudo." >&2; exit 1; }
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

echo "==> Paquets de base"
timedatectl set-timezone America/Toronto
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  openssh-server fail2ban prometheus-node-exporter ca-certificates chrony gnupg curl dnsutils

echo "==> Groupe ssh-admins"
getent group ssh-admins >/dev/null || groupadd ssh-admins
if [[ -n "${SUDO_USER:-}" ]]; then
  usermod -aG ssh-admins "$SUDO_USER"
  CLES="$(getent passwd "$SUDO_USER" | cut -d: -f6)/.ssh/authorized_keys"
  # Sécurité : ne jamais couper les mots de passe sans clé en place
  [[ -s "$CLES" ]] || { echo "ERREUR : $CLES est vide. Copiez d'abord votre clé." >&2; exit 1; }
  grep -q '^ssh-ed25519 ' "$CLES" || { echo "ERREUR : aucune clé Ed25519 dans $CLES." >&2; exit 1; }
fi

echo "==> Durcissement SSH"
[[ -f /etc/ssh/ssh_host_ed25519_key ]] || ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
install -m 644 "$REPO/reseau/ssh/01-durcissement.conf" /etc/ssh/sshd_config.d/01-durcissement.conf
sshd -t
systemctl restart ssh

echo "==> Fail2ban"
install -m 644 "$REPO/reseau/fail2ban/jail.local" /etc/fail2ban/jail.local
systemctl enable fail2ban
systemctl restart fail2ban

echo "==> CA interne EduTech"
if [[ -f "$REPO/pki/out/ca.crt" ]]; then
  install -m 644 "$REPO/pki/out/ca.crt" /usr/local/share/ca-certificates/edutech-ca.crt
  update-ca-certificates
else
  echo "   (pki/out/ca.crt absent : relancer après pki/gen-certs.sh)"
fi

echo "==> Node Exporter"
systemctl enable --now prometheus-node-exporter

echo "OK — $(hostname -s) durci. Tester une NOUVELLE connexion SSH avant de fermer celle-ci."
