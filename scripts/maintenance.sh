#!/usr/bin/env bash
# maintenance.sh — Maintenance hebdomadaire (contrôles + nettoyage)
set -Eeuo pipefail

JOURNAL="/var/log/edutech-maintenance.log"
SEUIL_DISQUE=85
ALERTES=0

journal() {
  local l; l="$(date '+%F %T') [$1] $2"
  echo "$l" >> "$JOURNAL"; [[ -t 1 ]] && echo "$l"
  logger -t edutech-maintenance "[$1] $2" || true
}
trap 'journal ERREUR "Échec ligne $LINENO (code $?)"' ERR

[[ $EUID -eq 0 ]] || { echo "Exécuter en root." >&2; exit 1; }
journal INFO "Début de la maintenance sur $(hostname -s)"

# 1. Espace disque
while read -r util point; do
  util="${util%\%}"
  if (( util >= SEUIL_DISQUE )); then
    journal ALERTE "Partition $point à ${util} %"; ALERTES=$((ALERTES + 1))
  fi
done < <(df -P -x tmpfs -x devtmpfs -x overlay -x squashfs | awk 'NR>1 {print $5, $6}')

# 2. Services critiques présents sur l'hôte
for svc in ssh fail2ban named isc-dhcp-server slapd sssd smbd cups docker nftables prometheus-node-exporter; do
  systemctl list-unit-files "$svc.service" &>/dev/null || continue
  systemctl is-enabled --quiet "$svc" 2>/dev/null || continue
  if systemctl is-active --quiet "$svc"; then
    journal INFO "Service $svc : actif"
  else
    journal ALERTE "Service $svc : INACTIF"; ALERTES=$((ALERTES + 1))
  fi
done

# 3. Conteneurs
if command -v docker >/dev/null; then
  while read -r nom etat; do
    [[ "$etat" == running ]] || { journal ALERTE "Conteneur $nom : $etat"; ALERTES=$((ALERTES + 1)); }
  done < <(docker ps -a --filter name=edutech- --format '{{.Names}} {{.State}}')
  docker image prune -f > /dev/null && journal INFO "Images Docker orphelines supprimées"
fi

# 4. Journaux système : conserver 2 semaines
journalctl --vacuum-time=2weeks > /dev/null 2>&1 && journal INFO "journald nettoyé (2 semaines)"

# 5. Mises à jour de sécurité disponibles (liste, sans installation)
apt-get update -qq
MAJ=$(apt-get -s upgrade | grep -c '^Inst' || true)
journal INFO "$MAJ paquet(s) à mettre à jour"

# 6. Bannissements Fail2ban
if command -v fail2ban-client >/dev/null; then
  BANNIS=$(fail2ban-client status sshd 2>/dev/null | awk -F: '/Currently banned/ {gsub(/ /,"",$2); print $2}')
  journal INFO "Fail2ban sshd : ${BANNIS:-0} IP bannie(s)"
fi

journal OK "Maintenance terminée — $ALERTES alerte(s)"
exit $(( ALERTES > 0 ? 2 : 0 ))
