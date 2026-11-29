#!/usr/bin/env bash
# 20-infra.sh — srv-infra : BIND9, DHCP, OpenLDAP (TLS), SSSD/PAM, Samba, CUPS, quotas, UFW
# Usage :
#   sudo LDAP_ADMIN_PASS='...' SSSD_BIND_PASS='...' USER_PASS='...' bash 20-infra.sh
set -Eeuo pipefail
trap 'echo "ERREUR ligne $LINENO" >&2' ERR
[[ $EUID -eq 0 ]] || { echo "Exécuter avec sudo." >&2; exit 1; }
: "${LDAP_ADMIN_PASS:?Définir LDAP_ADMIN_PASS}"
: "${SSSD_BIND_PASS:?Définir SSSD_BIND_PASS}"
: "${USER_PASS:?Définir USER_PASS (mot de passe initial des comptes de démo)}"

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IFACE="${IFACE:-ens33}"
BASE="dc=edutech,dc=local"
ADMIN_DN="cn=admin,$BASE"
UTILISATEURS=(jtremblay mgagnon lroy sbouchard)
ETUDIANTS=(lroy sbouchard)

[[ -f "$REPO/pki/out/ldap.crt" ]] || { echo "Lancer d'abord : sudo bash pki/gen-certs.sh" >&2; exit 1; }

echo "==> Adresse statique"
install -m 600 "$REPO/reseau/netplan/srv-infra.yaml" /etc/netplan/60-edutech.yaml
netplan apply

echo "==> Préconfiguration slapd"
debconf-set-selections <<EOF
slapd slapd/no_configuration boolean false
slapd slapd/domain string edutech.local
slapd shared/organization string EduTech Campus
slapd slapd/password1 password $LDAP_ADMIN_PASS
slapd slapd/password2 password $LDAP_ADMIN_PASS
slapd slapd/purge_database boolean true
slapd slapd/move_old_database boolean true
EOF

echo "==> Paquets"
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  bind9 bind9-utils isc-dhcp-server slapd ldap-utils \
  sssd sssd-ldap sssd-tools libnss-sss libpam-sss \
  samba smbclient acl quota cups printer-driver-cups-pdf ufw

# ------------------------------------------------------------------ DNS
echo "==> BIND9"
install -d -m 755 -o root -g bind /etc/bind/zones
install -m 644 "$REPO/reseau/dns/named.conf.options" /etc/bind/named.conf.options
install -m 644 "$REPO/reseau/dns/named.conf.local"   /etc/bind/named.conf.local
install -m 644 -g bind "$REPO/reseau/dns/db.edutech.local" /etc/bind/zones/db.edutech.local
install -m 644 -g bind "$REPO/reseau/dns/db.10.10"         /etc/bind/zones/db.10.10
named-checkconf
named-checkzone edutech.local      /etc/bind/zones/db.edutech.local
named-checkzone 10.10.in-addr.arpa /etc/bind/zones/db.10.10
systemctl enable named
systemctl restart named

# ------------------------------------------------------------------ DHCP
echo "==> DHCP"
install -m 644 "$REPO/reseau/dhcp/dhcpd.conf" /etc/dhcp/dhcpd.conf
sed -i "s/^INTERFACESv4=.*/INTERFACESv4=\"$IFACE\"/" /etc/default/isc-dhcp-server
dhcpd -t -cf /etc/dhcp/dhcpd.conf
systemctl enable isc-dhcp-server
systemctl restart isc-dhcp-server

# ------------------------------------------------------------------ OpenLDAP
echo "==> OpenLDAP : TLS"
install -d -m 750 -o root -g openldap /etc/ldap/tls
install -m 644 "$REPO/pki/out/ca.crt"   /etc/ldap/tls/ca.crt
install -m 644 "$REPO/pki/out/ldap.crt" /etc/ldap/tls/ldap.crt
install -m 640 -g openldap "$REPO/pki/out/ldap.key" /etc/ldap/tls/ldap.key
ldapmodify -Y EXTERNAL -H ldapi:/// -Q -f "$REPO/identite/ldap/04-tls.ldif"
sed -i 's|^SLAPD_SERVICES=.*|SLAPD_SERVICES="ldap://127.0.0.1/ ldaps:/// ldapi:///"|' /etc/default/slapd
systemctl restart slapd

echo "==> OpenLDAP : arbre DIT, groupes, utilisateurs"
for f in 01-structure 02-groupes 03-utilisateurs; do
  ldapadd -x -c -D "$ADMIN_DN" -w "$LDAP_ADMIN_PASS" -H ldapi:/// \
    -f "$REPO/identite/ldap/$f.ldif" || true        # -c : ignore les entrées déjà présentes
done

# Compte de service SSSD (lecture seule)
ldapadd -x -c -D "$ADMIN_DN" -w "$LDAP_ADMIN_PASS" -H ldapi:/// <<EOF || true
dn: cn=sssd,ou=services,$BASE
objectClass: organizationalRole
objectClass: simpleSecurityObject
cn: sssd
description: Compte de service SSSD (lecture)
userPassword: $(slappasswd -s "$SSSD_BIND_PASS")
EOF

# Mots de passe des comptes (hachés SSHA par slapd)
for u in "${UTILISATEURS[@]}"; do
  DN=$(ldapsearch -x -LLL -D "$ADMIN_DN" -w "$LDAP_ADMIN_PASS" -H ldapi:/// -b "$BASE" "(uid=$u)" dn | awk '/^dn:/ {print $2}')
  ldappasswd -x -D "$ADMIN_DN" -w "$LDAP_ADMIN_PASS" -H ldapi:/// -s "$USER_PASS" "$DN"
done

echo "==> OpenLDAP : liaisons anonymes interdites"
ldapmodify -Y EXTERNAL -H ldapi:/// -Q -f "$REPO/identite/ldap/05-securite.ldif"

# ------------------------------------------------------------------ SSSD / PAM
echo "==> SSSD + PAM"
install -m 600 "$REPO/identite/sssd/sssd.conf" /etc/sssd/sssd.conf
sed -i "s|__SSSD_BIND_PASS__|$SSSD_BIND_PASS|" /etc/sssd/sssd.conf
pam-auth-update --enable mkhomedir
systemctl enable sssd
systemctl restart sssd
sleep 3
getent passwd lroy > /dev/null || { echo "ERREUR : SSSD ne résout pas lroy" >&2; exit 1; }
getent group etudiants

# ------------------------------------------------------------------ Samba
echo "==> Samba : dossiers et droits POSIX"
for g in techniciens enseignants etudiants; do
  install -d -m 2770 -o root -g "$g" "/srv/samba/$g"
done
setfacl -m g:enseignants:rx -m d:g:enseignants:rx /srv/samba/etudiants     # lecture seule enseignants
for g in enseignants etudiants; do
  setfacl -m g:techniciens:rwx -m d:g:techniciens:rwx "/srv/samba/$g"     # techniciens : accès complet
done

install -m 644 "$REPO/identite/samba/smb.conf" /etc/samba/smb.conf
testparm -s > /dev/null
for u in "${UTILISATEURS[@]}"; do
  printf '%s\n%s\n' "$USER_PASS" "$USER_PASS" | smbpasswd -s -a "$u"
done
systemctl enable smbd
systemctl restart smbd
systemctl disable --now nmbd 2>/dev/null || true     # NetBIOS inutile (SMB3 direct sur 445)

# ------------------------------------------------------------------ Quotas
echo "==> Quotas disque (étudiants : 500 Mo souple / 600 Mo strict)"
if mount | grep -E ' / ' | grep -q 'usrquota'; then
  quotacheck -cugm / 2>/dev/null || true
  quotaon -v / || true
  for u in "${ETUDIANTS[@]}"; do
    setquota -u "$u" 512000 614400 0 0 /
  done
  repquota -s / | head -n 15
else
  cat <<'EOF'
   ATTENTION : quotas non activés sur /. Procédure :
     1. Ajouter ",usrquota,grpquota" aux options de / dans /etc/fstab
     2. sudo mount -o remount /
     3. Relancer ce script (ou : quotacheck -cugm / && quotaon / && setquota ...)
EOF
fi

# ------------------------------------------------------------------ CUPS
echo "==> CUPS"
install -m 640 -g lp "$REPO/identite/cups/cupsd.conf" /etc/cups/cupsd.conf
systemctl enable cups
systemctl restart cups
sleep 2
# Imprimante virtuelle PDF (créée par printer-driver-cups-pdf), partagée sur le réseau
if lpstat -p PDF &>/dev/null; then
  lpadmin -p PDF -o printer-is-shared=true -D "Imprimante PDF EduTech" -L "srv-infra"
  cupsenable PDF && cupsaccept PDF
fi
lpstat -t | head -n 10

# ------------------------------------------------------------------ Automatisation
echo "==> Sauvegardes planifiées"
if [[ ! -s /root/.edutech-backup.pass ]]; then
  openssl rand -base64 32 > /root/.edutech-backup.pass
  chmod 600 /root/.edutech-backup.pass
  echo "   Phrase de passe générée : /root/.edutech-backup.pass (à conserver hors serveur !)"
fi
chmod 750 "$REPO"/scripts/*.sh
install -m 644 "$REPO/scripts/cron/edutech"     /etc/cron.d/edutech
install -m 644 "$REPO/scripts/logrotate/edutech" /etc/logrotate.d/edutech

# ------------------------------------------------------------------ Pare-feu
bash "$REPO/reseau/ufw/ufw.sh" infra

echo "OK — srv-infra opérationnel."
