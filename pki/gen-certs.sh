#!/usr/bin/env bash
# gen-certs.sh — Autorité de certification interne + certificats serveurs (LDAPS, Nginx)
# Sortie : pki/out/ (ignoré par Git). À exécuter sur Linux, une seule fois.
set -Eeuo pipefail
export MSYS_NO_PATHCONV=1   # évite la conversion de "/C=CA/..." si lancé depuis Git Bash

OUT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/out"
mkdir -p "$OUT"
cd "$OUT"
umask 077

if [[ ! -f ca.key ]]; then
  openssl req -x509 -new -nodes -newkey rsa:4096 -sha256 -days 1825 \
    -keyout ca.key -out ca.crt \
    -subj "/C=CA/ST=Quebec/O=EduTech Campus/CN=EduTech Root CA"
  echo "CA créée : $OUT/ca.crt"
fi

# gen_cert <nom> <CN> <SAN...>
gen_cert() {
  local nom="$1" cn="$2"; shift 2
  local sans; sans="$(printf 'DNS:%s,' "$@")"; sans="${sans%,}"
  openssl req -new -nodes -newkey rsa:2048 -keyout "$nom.key" -out "$nom.csr" \
    -subj "/C=CA/ST=Quebec/O=EduTech Campus/CN=$cn"
  cat > "$nom.ext" <<EOF
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = $sans
EOF
  openssl x509 -req -in "$nom.csr" -CA ca.crt -CAkey ca.key -CAcreateserial \
    -days 825 -sha256 -extfile "$nom.ext" -out "$nom.crt"
  rm -f "$nom.csr" "$nom.ext"
  echo "Certificat : $OUT/$nom.crt ($sans)"
}

gen_cert ldap    ldap.edutech.local    ldap.edutech.local srv-infra.edutech.local
gen_cert edutech portail.edutech.local portail.edutech.local api.edutech.local grafana.edutech.local srv-web.edutech.local

chmod 644 ./*.crt
ls -l "$OUT"
