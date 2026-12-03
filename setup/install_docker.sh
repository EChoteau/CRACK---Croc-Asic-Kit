#!/usr/bin/env bash
# =============================================================================
#  CRACK - Croc AsiC Kit
#  install_docker.sh : installation de Docker Engine (dépôt officiel Docker)
#                      sur Ubuntu 22.04 / 24.04.
#
#  Usage :   bash setup/install_docker.sh          (PAS "source")
#            bash setup/install_docker.sh --no-test (sans le test hello-world)
#
#  Le script :
#    1. vérifie la distribution et l'accès sudo ;
#    2. retire les paquets Docker non officiels (docker.io, podman-docker...) ;
#    3. ajoute le dépôt officiel Docker et installe Docker Engine + plugins ;
#    4. configure le proxy pour le démon Docker si HTTP(S)_PROXY est défini ;
#    5. ajoute l'utilisateur courant au groupe "docker" ;
#    6. teste l'installation et écrit les versions dans un fichier.
#
#  Il peut être relancé sans risque (idempotent).
# =============================================================================
# --- Garde-fou : refuser d'être sourcé (avant set -e, qui toucherait ton shell)
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    echo "Ce script doit être exécuté avec 'bash', pas 'source'." >&2
    return 1
fi

set -euo pipefail

# --- Paramètres --------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="${SCRIPT_DIR}/logs"
LOG_FILE="${LOG_DIR}/install_docker_$(date +%Y%m%d_%H%M%S).log"
VERSIONS_FILE="${SCRIPT_DIR}/versions_docker.txt"
RUN_TEST=1
TARGET_USER="${SUDO_USER:-$USER}"

for arg in "$@"; do
    case "$arg" in
        --no-test) RUN_TEST=0 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "Option inconnue : $arg" >&2; exit 1 ;;
    esac
done

mkdir -p "$LOG_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1

info()  { printf '\033[1;34m[INFO]\033[0m  %s\n' "$*"; }
ok()    { printf '\033[1;32m[ OK ]\033[0m  %s\n' "$*"; }
warn()  { printf '\033[1;33m[WARN]\033[0m  %s\n' "$*"; }
die()   { printf '\033[1;31m[ERR ]\033[0m  %s\n' "$*" >&2; exit 1; }
trap 'die "Échec ligne $LINENO. Voir le log : $LOG_FILE"' ERR

# --- 1. Vérifications --------------------------------------------------------
info "Log : $LOG_FILE"

[[ -r /etc/os-release ]] || die "/etc/os-release introuvable."
# shellcheck disable=SC1091
. /etc/os-release
[[ "${ID}" == "ubuntu" ]] || die "Distribution non supportée : ${ID} (Ubuntu attendu)."
CODENAME="${UBUNTU_CODENAME:-$VERSION_CODENAME}"
info "Système : ${PRETTY_NAME} (${CODENAME}), arch $(dpkg --print-architecture)"

if [[ $EUID -eq 0 && -z "${SUDO_USER:-}" ]]; then
    warn "Lancé en root direct : aucun utilisateur ne sera ajouté au groupe docker."
fi
sudo -v || die "Droits sudo nécessaires."

# Proxy : on le lit AVANT sudo, car sudo efface ces variables par défaut.
PROXY_HTTP="${HTTP_PROXY:-${http_proxy:-}}"
PROXY_HTTPS="${HTTPS_PROXY:-${https_proxy:-$PROXY_HTTP}}"
PROXY_NO="${NO_PROXY:-${no_proxy:-localhost,127.0.0.1}}"
SUDO_ENV=()
if [[ -n "$PROXY_HTTP" ]]; then
    info "Proxy détecté : $PROXY_HTTP"
    SUDO_ENV=(env "http_proxy=$PROXY_HTTP" "https_proxy=$PROXY_HTTPS" "no_proxy=$PROXY_NO")
fi
SUDO() { sudo "${SUDO_ENV[@]}" "$@"; }

# --- 2. Retrait des paquets conflictuels -------------------------------------
info "Retrait des paquets Docker non officiels s'ils sont présents..."
CONFLICTS=(docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc)
TO_REMOVE=()
for p in "${CONFLICTS[@]}"; do
    dpkg -s "$p" &>/dev/null && TO_REMOVE+=("$p")
done
if ((${#TO_REMOVE[@]})); then
    SUDO apt-get remove -y "${TO_REMOVE[@]}"
    ok "Retirés : ${TO_REMOVE[*]}"
else
    ok "Aucun paquet conflictuel."
fi

# --- 3. Dépôt officiel + installation ----------------------------------------
info "Installation des prérequis..."
SUDO apt-get update
SUDO apt-get install -y ca-certificates curl

info "Ajout de la clé et du dépôt Docker..."
SUDO install -m 0755 -d /etc/apt/keyrings
SUDO curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
SUDO chmod a+r /etc/apt/keyrings/docker.asc

echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu ${CODENAME} stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null

SUDO apt-get update
info "Installation de Docker Engine..."
SUDO apt-get install -y \
    docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
ok "Docker Engine installé."

# --- 4. Proxy pour le démon Docker (docker pull) -----------------------------
if [[ -n "$PROXY_HTTP" ]]; then
    info "Configuration du proxy pour le démon Docker..."
    sudo mkdir -p /etc/systemd/system/docker.service.d
    sudo tee /etc/systemd/system/docker.service.d/http-proxy.conf >/dev/null <<EOF
[Service]
Environment="HTTP_PROXY=${PROXY_HTTP}"
Environment="HTTPS_PROXY=${PROXY_HTTPS}"
Environment="NO_PROXY=${PROXY_NO}"
EOF
    sudo systemctl daemon-reload
    ok "Proxy du démon configuré."
fi

sudo systemctl enable --now docker.service containerd.service
sudo systemctl restart docker
ok "Service docker actif."

# --- 5. Groupe docker ---------------------------------------------------------
if [[ "$TARGET_USER" != "root" ]]; then
    getent group docker >/dev/null || sudo groupadd docker
    if id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx docker; then
        ok "$TARGET_USER est déjà dans le groupe docker."
    else
        sudo usermod -aG docker "$TARGET_USER"
        ok "$TARGET_USER ajouté au groupe docker."
        NEED_RELOGIN=1
    fi
fi

# --- 6. Test + versions -------------------------------------------------------
if (( RUN_TEST )); then
    info "Test : docker run hello-world..."
    sudo docker run --rm hello-world >/dev/null && ok "hello-world OK."
fi

{
    echo "# CRACK - versions environnement Docker"
    echo "date        : $(date -Iseconds)"
    echo "host        : $(hostname)"
    echo "os          : ${PRETTY_NAME}"
    echo "kernel      : $(uname -r)"
    echo "docker      : $(docker --version)"
    echo "compose     : $(docker compose version 2>/dev/null || echo n/a)"
    echo "buildx      : $(docker buildx version 2>/dev/null || echo n/a)"
    echo "containerd  : $(containerd --version 2>/dev/null || echo n/a)"
} > "$VERSIONS_FILE"
ok "Versions écrites dans $VERSIONS_FILE"

echo
ok "Installation terminée."
if [[ "${NEED_RELOGIN:-0}" == 1 ]]; then
    warn "Déconnecte-toi puis reconnecte-toi (ou lance 'newgrp docker')"
    warn "pour utiliser docker sans sudo. Vérifie ensuite avec : docker run --rm hello-world"
fi
