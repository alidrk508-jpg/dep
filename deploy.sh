#!/bin/bash

# ============================================================
#   Script de déploiement - DNS, DHCP, FTP
#   Domaine     : labo.local
#   Serveur     : 192.168.210.148 (Ubuntu)
#   ESXi        : 192.168.210.141
#   vCenter     : 192.168.210.147
# ============================================================

# Couleurs
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Variables
SERVER_IP="192.168.210.148"
ESXI_IP="192.168.210.141"
VCENTER_IP="192.168.210.147"
GATEWAY="192.168.210.2"
DOMAIN="labo.local"
DHCP_RANGE_START="192.168.210.100"
DHCP_RANGE_END="192.168.210.200"
FTP_USER="ftplabo"
FTP_PASS="Labo@2024"
INTERFACE="ens160"

echo -e "${BLUE}"
echo "============================================================"
echo "   DÉPLOIEMENT DNS + DHCP + FTP - labo.local"
echo "============================================================"
echo -e "${NC}"

# Vérifier que le script est lancé en root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}[ERREUR] Ce script doit être exécuté en tant que root (sudo)${NC}"
    exit 1
fi

# ============================================================
# ÉTAPE 1 : Mise à jour du système
# ============================================================
echo -e "${YELLOW}[1/4] Mise à jour du système...${NC}"
apt update -y && apt upgrade -y
echo -e "${GREEN}[OK] Système mis à jour${NC}"

# ============================================================
# ÉTAPE 2 : INSTALLATION ET CONFIGURATION DNS (BIND9)
# ============================================================
echo -e "${YELLOW}[2/4] Installation et configuration DNS (BIND9)...${NC}"

apt install -y bind9 bind9utils bind9-doc

# Configuration principale named.conf.local
cat > /etc/bind/named.conf.local << EOF
// Zone directe
zone "${DOMAIN}" {
    type master;
    file "/etc/bind/db.${DOMAIN}";
};

// Zone inverse
zone "210.168.192.in-addr.arpa" {
    type master;
    file "/etc/bind/db.192.168.210";
};
EOF

# Configuration named.conf.options
cat > /etc/bind/named.conf.options << EOF
options {
    directory "/var/cache/bind";

    forwarders {
        8.8.8.8;
        8.8.4.4;
    };

    dnssec-validation auto;
    listen-on { any; };
    allow-query { any; };
};
EOF

# Fichier de zone directe
cat > /etc/bind/db.${DOMAIN} << EOF
\$TTL    604800
@       IN      SOA     ns1.${DOMAIN}. admin.${DOMAIN}. (
                              2         ; Serial
                         604800         ; Refresh
                          86400         ; Retry
                        2419200         ; Expire
                         604800 )       ; Negative Cache TTL

; Serveur de noms
@       IN      NS      ns1.${DOMAIN}.

; Enregistrements A
ns1     IN      A       ${SERVER_IP}
server  IN      A       ${SERVER_IP}
esxi    IN      A       ${ESXI_IP}
vcenter IN      A       ${VCENTER_IP}
ftp     IN      A       ${SERVER_IP}
dhcp    IN      A       ${SERVER_IP}
EOF

# Fichier de zone inverse
cat > /etc/bind/db.192.168.210 << EOF
\$TTL    604800
@       IN      SOA     ns1.${DOMAIN}. admin.${DOMAIN}. (
                              2         ; Serial
                         604800         ; Refresh
                          86400         ; Retry
                        2419200         ; Expire
                         604800 )       ; Negative Cache TTL

; Serveur de noms
@       IN      NS      ns1.${DOMAIN}.

; Résolution inverse
148     IN      PTR     ns1.${DOMAIN}.
148     IN      PTR     server.${DOMAIN}.
141     IN      PTR     esxi.${DOMAIN}.
147     IN      PTR     vcenter.${DOMAIN}.
EOF

# Vérification de la configuration
named-checkconf
named-checkzone ${DOMAIN} /etc/bind/db.${DOMAIN}
named-checkzone 210.168.192.in-addr.arpa /etc/bind/db.192.168.210

# Démarrage et activation
systemctl restart bind9
systemctl enable bind9

if systemctl is-active --quiet bind9; then
    echo -e "${GREEN}[OK] DNS (BIND9) installé et actif${NC}"
else
    echo -e "${RED}[ERREUR] DNS (BIND9) n'a pas démarré correctement${NC}"
fi

# ============================================================
# ÉTAPE 3 : INSTALLATION ET CONFIGURATION DHCP
# ============================================================
echo -e "${YELLOW}[3/4] Installation et configuration DHCP...${NC}"

apt install -y isc-dhcp-server

# Configuration dhcpd.conf
cat > /etc/dhcp/dhcpd.conf << EOF
# Paramètres globaux
default-lease-time 600;
max-lease-time 7200;
authoritative;

# Domaine et DNS
option domain-name "${DOMAIN}";
option domain-name-servers ${SERVER_IP};

# Subnet 192.168.210.0/24
subnet 192.168.210.0 netmask 255.255.255.0 {
    range ${DHCP_RANGE_START} ${DHCP_RANGE_END};
    option routers ${GATEWAY};
    option broadcast-address 192.168.210.255;
    option domain-name-servers ${SERVER_IP};
    option domain-name "${DOMAIN}";
}

# Réservations IP fixes
host esxi {
    hardware ethernet 00:00:00:00:00:00;
    fixed-address ${ESXI_IP};
}

host vcenter {
    hardware ethernet 00:00:00:00:00:01;
    fixed-address ${VCENTER_IP};
}
EOF

# Définir l'interface réseau
sed -i "s/INTERFACESv4=\"\"/INTERFACESv4=\"${INTERFACE}\"/" /etc/default/isc-dhcp-server

# Démarrage et activation
systemctl restart isc-dhcp-server
systemctl enable isc-dhcp-server

if systemctl is-active --quiet isc-dhcp-server; then
    echo -e "${GREEN}[OK] DHCP installé et actif${NC}"
else
    echo -e "${RED}[ERREUR] DHCP n'a pas démarré - vérifiez l'interface réseau${NC}"
    echo -e "${YELLOW}[INFO] Interface actuelle configurée : ${INTERFACE}${NC}"
    echo -e "${YELLOW}[INFO] Vérifiez avec : ip a${NC}"
fi

# ============================================================
# ÉTAPE 4 : INSTALLATION ET CONFIGURATION FTP (vsftpd)
# ============================================================
echo -e "${YELLOW}[4/4] Installation et configuration FTP (vsftpd)...${NC}"

apt install -y vsftpd

# Sauvegarde de la config originale
cp /etc/vsftpd.conf /etc/vsftpd.conf.bak

# Configuration vsftpd.conf
cat > /etc/vsftpd.conf << EOF
listen=YES
listen_ipv6=NO

# Authentification
anonymous_enable=NO
local_enable=YES
write_enable=YES
local_umask=022

# Logs
dirmessage_enable=YES
use_localtime=YES
xferlog_enable=YES
xferlog_file=/var/log/vsftpd.log

# Connexion
connect_from_port_20=YES
idle_session_timeout=600
data_connection_timeout=120

# Sécurité
chroot_local_user=YES
allow_writeable_chroot=YES
secure_chroot_dir=/var/run/vsftpd/empty
pam_service_name=vsftpd

# Mode passif
pasv_enable=YES
pasv_min_port=40000
pasv_max_port=50000
pasv_address=${SERVER_IP}

# Liste utilisateurs autorisés
userlist_enable=YES
userlist_file=/etc/vsftpd.userlist
userlist_deny=NO
EOF

# Créer l'utilisateur FTP
if id "${FTP_USER}" &>/dev/null; then
    echo -e "${YELLOW}[INFO] Utilisateur ${FTP_USER} existe déjà${NC}"
else
    useradd -m -s /bin/bash ${FTP_USER}
    echo "${FTP_USER}:${FTP_PASS}" | chpasswd
fi

# Créer la structure de dossiers FTP
mkdir -p /home/${FTP_USER}/ftp/fichiers
chown nobody:nogroup /home/${FTP_USER}/ftp
chmod a-w /home/${FTP_USER}/ftp
chown ${FTP_USER}:${FTP_USER} /home/${FTP_USER}/ftp/fichiers

# Ajouter l'utilisateur à la liste autorisée
echo "${FTP_USER}" > /etc/vsftpd.userlist

# Démarrage et activation
systemctl restart vsftpd
systemctl enable vsftpd

if systemctl is-active --quiet vsftpd; then
    echo -e "${GREEN}[OK] FTP (vsftpd) installé et actif${NC}"
else
    echo -e "${RED}[ERREUR] FTP (vsftpd) n'a pas démarré correctement${NC}"
fi

# ============================================================
# RÉSUMÉ FINAL
# ============================================================
echo -e "${BLUE}"
echo "============================================================"
echo "   RÉSUMÉ DU DÉPLOIEMENT"
echo "============================================================"
echo -e "${NC}"

echo -e "Domaine       : ${GREEN}${DOMAIN}${NC}"
echo -e "Serveur IP    : ${GREEN}${SERVER_IP}${NC}"
echo -e "ESXi IP       : ${GREEN}${ESXI_IP}${NC}"
echo -e "vCenter IP    : ${GREEN}${VCENTER_IP}${NC}"
echo -e "Plage DHCP    : ${GREEN}${DHCP_RANGE_START} - ${DHCP_RANGE_END}${NC}"
echo -e "FTP User      : ${GREEN}${FTP_USER}${NC}"
echo -e "FTP Password  : ${GREEN}${FTP_PASS}${NC}"
echo ""
echo -e "${YELLOW}Statut des services :${NC}"
echo -e "DNS  (bind9)          : $(systemctl is-active bind9)"
echo -e "DHCP (isc-dhcp-server): $(systemctl is-active isc-dhcp-server)"
echo -e "FTP  (vsftpd)         : $(systemctl is-active vsftpd)"
echo ""
echo -e "${YELLOW}Commandes de test :${NC}"
echo -e "DNS  : nslookup vcenter.${DOMAIN} ${SERVER_IP}"
echo -e "DNS  : nslookup esxi.${DOMAIN} ${SERVER_IP}"
echo -e "FTP  : ftp ${SERVER_IP}"
echo -e "DHCP : journalctl -u isc-dhcp-server -f"
echo ""
echo -e "${GREEN}Déploiement terminé !${NC}"
