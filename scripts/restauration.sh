#!/usr/bin/env bash
# restauration.sh — Restauration après incident (PRA)
# Usage :
#   sudo restauration.sh <archive.tar.gz.gpg> --lister
#   sudo restauration.sh <archive.tar.gz.gpg> --db
#   sudo restauration.sh <archive.tar.gz.gpg> --ldap
#   sudo restauration.sh <archive.tar.gz.gpg> --volume <nom_volume>
set -Eeuo pipefail
umask 077

ARCHIVE="${1:?Usage : restauration.sh <archive.gpg> --lister|--db|--ldap|--volume <nom>}"
ACTION="${2:?Action manquante}"
PASSFILE="${PASSFILE:-/root/.edutech-backup.pass}"
COMPOSE_DIR="${COMPOSE_DIR:-/opt/edutech/docker}"
JOURNAL="/var/log/edutech-backup.log"
TRAVAIL="$(mktemp -d)"

journal()   { local l; l="$(date '+%F %T') [$1] RESTAURATION $2"; echo "$l" | tee -a "$JOURNAL"; }
trap 'journal ERREUR "Échec ligne $LINENO (code $?)"' ERR
trap 'rm -rf "$TRAVAIL"' EXIT

confirmer() {
  read -r -p "$1 Tapez OUI pour continuer : " rep
  [[ "$rep" == "OUI" ]] || { echo "Annulé."; exit 1; }
}

[[ $EUID -eq 0 ]] || { echo "Exécuter en root." >&2; exit 1; }
[[ -f "$ARCHIVE" ]] || { echo "Archive introuvable : $ARCHIVE" >&2; exit 1; }

# 1. Vérification de l'empreinte
if [[ -f "$ARCHIVE.sha256" ]]; then
  ( cd "$(dirname "$ARCHIVE")" && sha256sum -c "$(basename "$ARCHIVE").sha256" )
fi

# 2. Déchiffrement + extraction
gpg --batch --quiet --pinentry-mode loopback --passphrase-file "$PASSFILE" -d "$ARCHIVE" \
  | tar xzf - -C "$TRAVAIL"
journal INFO "Archive déchiffrée : $(basename "$ARCHIVE")"

case "$ACTION" in
  --lister)
    find "$TRAVAIL" -type f -printf '%P\t%s octets\n' | sort
    ;;

  --db)
    [[ -f "$TRAVAIL/postgres.dump" ]] || { echo "Pas de dump PostgreSQL dans l'archive." >&2; exit 1; }
    set -a; source "$COMPOSE_DIR/.env"; set +a
    confirmer "La base $POSTGRES_DB sera écrasée."
    docker exec -i edutech-db pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
      --clean --if-exists --no-owner < "$TRAVAIL/postgres.dump"
    journal OK "Base PostgreSQL restaurée"
    ;;

  --ldap)
    [[ -f "$TRAVAIL/ldap-donnees.ldif" ]] || { echo "Pas de LDIF dans l'archive." >&2; exit 1; }
    confirmer "L'annuaire LDAP actuel sera remplacé (copie conservée dans /var/lib/ldap.avant-restauration)."
    systemctl stop slapd
    rm -rf /var/lib/ldap.avant-restauration
    cp -a /var/lib/ldap /var/lib/ldap.avant-restauration
    find /var/lib/ldap -mindepth 1 -delete
    slapadd -n 1 -l "$TRAVAIL/ldap-donnees.ldif"
    chown -R openldap:openldap /var/lib/ldap
    systemctl start slapd
    journal OK "Annuaire LDAP restauré ($(grep -c '^dn:' "$TRAVAIL/ldap-donnees.ldif") entrées)"
    ;;

  --volume)
    VOL="${3:?Nom du volume manquant (ex. edutech_grafana_data)}"
    [[ -f "$TRAVAIL/volumes/$VOL.tar.gz" ]] || { echo "Volume $VOL absent de l'archive." >&2; exit 1; }
    confirmer "Le volume $VOL sera écrasé. Les conteneurs qui l'utilisent seront arrêtés."
    CONTENEURS="$(docker ps -q --filter volume="$VOL")"
    [[ -n "$CONTENEURS" ]] && docker stop $CONTENEURS
    docker run --rm -v "$VOL":/data -v "$TRAVAIL/volumes":/backup:ro alpine:3.20 \
      sh -c "find /data -mindepth 1 -delete && tar xzf /backup/$VOL.tar.gz -C /data"
    [[ -n "$CONTENEURS" ]] && docker start $CONTENEURS
    journal OK "Volume $VOL restauré"
    ;;

  *)
    echo "Action inconnue : $ACTION" >&2; exit 1 ;;
esac
