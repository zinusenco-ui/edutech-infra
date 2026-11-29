#!/usr/bin/env bash
# sauvegarde.sh — Sauvegarde chiffrée EduTech (PCA/PRA)
# Détecte automatiquement les composants présents sur l'hôte :
#   - srv-web   : PostgreSQL (pg_dump) + volumes Docker
#   - srv-infra : OpenLDAP (slapcat config + données) + configs /etc
# Archive chiffrée AES-256 (GPG symétrique), empreinte SHA-256, test d'intégrité, rétention.
#
# Variables (surchargables) : DEST, RETENTION_JOURS, PASSFILE, COMPOSE_DIR, DEST_DISTANT
set -Eeuo pipefail
umask 077

DEST="${DEST:-/var/backups/edutech}"
RETENTION_JOURS="${RETENTION_JOURS:-7}"
PASSFILE="${PASSFILE:-/root/.edutech-backup.pass}"
COMPOSE_DIR="${COMPOSE_DIR:-/opt/edutech/docker}"
DEST_DISTANT="${DEST_DISTANT:-}"          # ex. admin@10.10.99.10:/srv/backups (optionnel)
JOURNAL="/var/log/edutech-backup.log"
HORODATAGE="$(date +%Y%m%d-%H%M%S)"
HOTE="$(hostname -s)"
NOM="edutech-${HOTE}-${HORODATAGE}"
TRAVAIL="$(mktemp -d)"
DONNEES="$TRAVAIL/donnees"; mkdir -p "$DONNEES"
DEBUT=$SECONDS

journal() {
  local ligne; ligne="$(date '+%F %T') [$1] $2"
  echo "$ligne" >> "$JOURNAL"
  [[ -t 1 ]] && echo "$ligne"
  logger -t edutech-backup "[$1] $2" || true
}
echec()     { journal ERREUR "Échec à la ligne $1 (code $2) — sauvegarde interrompue"; exit "$2"; }
nettoyage() { rm -rf "$TRAVAIL"; }
trap 'echec "$LINENO" "$?"' ERR
trap nettoyage EXIT

# ---------- Vérifications ----------
[[ $EUID -eq 0 ]] || { echo "Exécuter en root." >&2; exit 1; }
command -v gpg >/dev/null || { journal ERREUR "gpg absent"; exit 1; }
[[ -s "$PASSFILE" ]] || { journal ERREUR "Phrase de passe absente : $PASSFILE"; exit 1; }
mkdir -p "$DEST"

LIBRE_MO=$(df -Pm "$DEST" | awk 'NR==2 {print $4}')
(( LIBRE_MO > 1024 )) || { journal ERREUR "Espace insuffisant dans $DEST (${LIBRE_MO} Mo)"; exit 1; }

journal INFO "Début de la sauvegarde $NOM"
COMPOSANTS=()

# ---------- PostgreSQL + volumes Docker ----------
if command -v docker >/dev/null && docker ps --format '{{.Names}}' | grep -qx edutech-db; then
  set -a; source "$COMPOSE_DIR/.env"; set +a
  docker exec edutech-db pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc > "$DONNEES/postgres.dump"
  journal INFO "PostgreSQL : $(du -h "$DONNEES/postgres.dump" | cut -f1)"

  mkdir -p "$DONNEES/volumes"
  for vol in $(docker volume ls -q --filter label=com.docker.compose.project=edutech); do
    docker run --rm -v "$vol":/data:ro -v "$DONNEES/volumes":/backup alpine:3.20 \
      tar czf "/backup/${vol}.tar.gz" -C /data .
    journal INFO "Volume $vol archivé"
  done
  cp "$COMPOSE_DIR/.env" "$DONNEES/docker.env"
  COMPOSANTS+=(postgres volumes)
fi

# ---------- OpenLDAP ----------
if command -v slapcat >/dev/null; then
  slapcat -n 0 -l "$DONNEES/ldap-config.ldif"
  slapcat -n 1 -l "$DONNEES/ldap-donnees.ldif"
  journal INFO "LDAP : $(grep -c '^dn:' "$DONNEES/ldap-donnees.ldif") entrées"
  tar czf "$DONNEES/etc-services.tar.gz" -C / \
    etc/bind etc/dhcp etc/samba etc/cups etc/sssd etc/ldap 2>/dev/null || true
  COMPOSANTS+=(ldap configs)
fi

(( ${#COMPOSANTS[@]} > 0 )) || { journal ERREUR "Aucun composant à sauvegarder"; exit 1; }

# ---------- Archive + chiffrement ----------
tar czf "$TRAVAIL/$NOM.tar.gz" -C "$DONNEES" .
gpg --batch --yes --pinentry-mode loopback --passphrase-file "$PASSFILE" \
    --symmetric --cipher-algo AES256 -o "$DEST/$NOM.tar.gz.gpg" "$TRAVAIL/$NOM.tar.gz"
( cd "$DEST" && sha256sum "$NOM.tar.gz.gpg" > "$NOM.tar.gz.gpg.sha256" )

# ---------- Test d'intégrité (déchiffrement + lecture de l'archive) ----------
gpg --batch --quiet --pinentry-mode loopback --passphrase-file "$PASSFILE" \
    -d "$DEST/$NOM.tar.gz.gpg" | tar tzf - > /dev/null
journal INFO "Intégrité vérifiée : $NOM.tar.gz.gpg ($(du -h "$DEST/$NOM.tar.gz.gpg" | cut -f1))"

# ---------- Copie hors site (optionnelle) ----------
if [[ -n "$DEST_DISTANT" ]]; then
  scp -q "$DEST/$NOM.tar.gz.gpg" "$DEST/$NOM.tar.gz.gpg.sha256" "$DEST_DISTANT/"
  journal INFO "Copie distante vers $DEST_DISTANT"
fi

# ---------- Rétention ----------
SUPPR=$(find "$DEST" -name 'edutech-*.gpg*' -mtime +"$RETENTION_JOURS" -print -delete | wc -l)
journal INFO "Rétention ${RETENTION_JOURS} j : $SUPPR fichier(s) supprimé(s)"

journal OK "Sauvegarde terminée [${COMPOSANTS[*]}] en $((SECONDS - DEBUT)) s"
