# EduTech Campus — Infrastructure Linux & DevSecOps

Projet 2026 — Administration des réseaux (420-3R4-VL), Cégep de Valleyfield.
Plateforme d'hébergement sécurisée et observable pour la SaaS d'apprentissage **EduTech Campus Inc.**

| Rôle | Responsabilités |
|---|---|
| Administrateur Réseau & Identité | Socle IP, pare-feu, SSH/bastion, DNS/DHCP, OpenLDAP, PAM/SSSD, Samba, CUPS |
| Ingénieur DevSecOps & Cloud | Docker Compose, Nginx TLS, scripts Bash, sauvegardes, Prometheus/Grafana |

---

## 1. Architecture

```
                     Internet / NAT VMware
                              │ ens33 (DHCP)
                    ┌─────────┴─────────┐
                    │   gw-01 (nftables)│  routage + NAT + relais DHCP
                    └──┬───────┬──────┬─┘
            ens34      │       │      │      ens36
     DMZ 10.10.10.0/24 │       │      │ MGMT 10.10.99.0/24
     ┌─────────────────┴┐      │     ┌┴───────────────────┐
     │ srv-web .10      │      │     │ bastion .10        │
     │ Docker : Nginx,  │      │     │ SSH Ed25519 +      │
     │ portail, API, DB,│      │     │ Fail2ban           │
     │ Prometheus,      │      │     └────────────────────┘
     │ Grafana, cAdvisor│      │ ens35
     └──────────────────┘      │ LAN 10.10.20.0/24
                     ┌─────────┴──────────┐
                     │ srv-infra .10      │
                     │ BIND9, DHCP,       │
                     │ OpenLDAP, Samba,   │
                     │ CUPS               │
                     └────────────────────┘
```

Plan d'adressage et matrice des flux : [`docs/architecture.md`](docs/architecture.md).

## 2. Arborescence

```
reseau/      netplan, nftables (gw), UFW (serveurs), SSH, Fail2ban, BIND9, DHCP
identite/    OpenLDAP (LDIF), SSSD, Samba, CUPS
docker/      docker-compose.yml, Nginx, portail, API, PostgreSQL, monitoring
scripts/     install/ (par hôte), sauvegarde.sh, restauration.sh, maintenance.sh, cron, logrotate
pki/         gen-certs.sh (CA interne + certificats TLS)
docs/        architecture, exemple de config SSH client
```

## 3. Prérequis

- 4 VM **Ubuntu Server 24.04 LTS** : `gw-01`, `bastion`, `srv-infra`, `srv-web`.
- Noms d'interfaces supposés `ens33…ens36` (VMware) : adapter dans `reseau/netplan/` et `reseau/nftables/nftables.conf`.
- Dépôt cloné dans **`/opt/edutech`** sur chaque serveur.
- Une paire de clés **Ed25519** sur le poste admin : `ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_edutech`.

## 4. Installation (ordre)

```bash
# Sur chaque VM
sudo git clone https://github.com/<organisation>/<depot>.git /opt/edutech
cd /opt/edutech

# 0. PKI (une seule fois, sur srv-infra) puis copier pki/out/ vers srv-web
sudo bash pki/gen-certs.sh

# 1. Toutes les VM (copier d'abord votre clé : ssh-copy-id)
sudo bash scripts/install/00-commun.sh

# 2. Passerelle
sudo bash scripts/install/10-passerelle.sh

# 3. Serveur d'infrastructure
sudo LDAP_ADMIN_PASS='***' SSSD_BIND_PASS='***' USER_PASS='***' \
     bash scripts/install/20-infra.sh

# 4. Serveur web / conteneurs
cp docker/.env.example docker/.env && nano docker/.env
sudo SSSD_BIND_PASS='***' bash scripts/install/30-web.sh

# 5. Bastion
sudo bash reseau/ufw/ufw.sh bastion
```

## 5. Vérifications (démonstration)

| Test | Commande |
|---|---|
| SSH par clé via bastion | `ssh -F docs/ssh_config.exemple srv-infra` |
| Mot de passe refusé | `ssh -o PubkeyAuthentication=no bastion` → *Permission denied (publickey)* |
| DNS | `dig @10.10.20.10 portail.edutech.local +short` / `dig -x 10.10.10.10 @10.10.20.10` |
| DHCP | `sudo dhcp-lease-list` (srv-infra) |
| LDAP | `ldapsearch -H ldaps://ldap.edutech.local -D cn=admin,dc=edutech,dc=local -W -b dc=edutech,dc=local uid` |
| PAM/SSSD | `getent passwd lroy` · `id mgagnon` · `su - lroy` |
| Samba | `smbclient //srv-infra/etudiants -U lroy -c ls` |
| CUPS | `lpstat -h print.edutech.local:631 -p` · `lp -d PDF fichier.txt` |
| HTTPS + en-têtes | `curl -kI https://portail.edutech.local` |
| Rate limiting | `for i in $(seq 60); do curl -sko /dev/null -w '%{http_code}\n' https://portail.edutech.local/api/sante; done \| sort \| uniq -c` |
| Isolation DB | `docker exec edutech-portail ping -c1 db` → échec attendu |
| Sauvegarde | `sudo /opt/edutech/scripts/sauvegarde.sh && ls -lh /var/backups/edutech` |
| Panne simulée | `docker stop edutech-api` → alerte **ConteneurArrete** dans Grafana → `docker start edutech-api` |

Grafana : `https://grafana.edutech.local` (accessible depuis le réseau de gestion uniquement).
Tableau de bord provisionné : **EduTech › Santé infrastructure**. Option : importer aussi le tableau *Node Exporter Full* (ID 1860).
Les règles d'alerte Prometheus apparaissent dans **Grafana › Alerting › Alert rules** (règles gérées par la source de données).

## 6. Sauvegardes (PCA/PRA)

- `scripts/sauvegarde.sh` : PostgreSQL (`pg_dump`), volumes Docker, OpenLDAP (`slapcat`) → archive **chiffrée AES-256 (GPG)**, empreinte SHA-256, test d'intégrité, rétention 7 jours, journal `/var/log/edutech-backup.log`.
- Planification : `scripts/cron/edutech` (quotidien 2 h 15, maintenance dimanche 3 h 30).
- Restauration : `sudo scripts/restauration.sh <archive.gpg> --db|--ldap|--volume <nom>`.

## 7. Flux Git

- `main` protégée : aucun commit direct, fusion par Pull Request relue par l'équipier.
- Branches de fonctionnalité : `feature/reseau-nftables`, `feature/ldap`, `feature/docker-nginx`, `feature/monitoring`…
- Messages de commit : `type(portée): description` — ex. `feat(dns): zone inverse 10.10.in-addr.arpa`.

## 8. Sécurité — points clés

- Politique par défaut **DROP** (nftables) / **deny incoming** (UFW) ; seuls les flux de la matrice sont ouverts.
- SSH : clés Ed25519 uniquement, pas de root, pas de mot de passe, Fail2ban.
- LDAP : LDAPS (636), liaison anonyme interdite, compte de service en lecture pour SSSD.
- Samba : SMB3 chiffré obligatoire, partages masqués selon les droits (`access based share enum`).
- Docker : réseau `backend` **interne** (DB injoignable depuis Internet et le portail), `no-new-privileges`, seuls 80/443 publiés.
- Nginx : TLS 1.2/1.3, HTTP/2, HSTS, CSP, X-Frame-Options, limitation de débit.
- Secrets hors Git : `docker/.env`, `pki/out/`, phrase de passe de sauvegarde (`/root/.edutech-backup.pass`).
