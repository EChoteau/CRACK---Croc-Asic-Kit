#!/usr/bin/env bash
# =============================================================================
#  CRACK - Croc AsiC Kit
#  install_native.sh : installation NATIVE (hors conteneur) des outils du flot
#                      open-source de Croc, aux mêmes versions que le conteneur.
#
#  Usage :
#    bash setup/install_native.sh internet [options]   # sources depuis Internet
#    bash setup/install_native.sh cime     [options]   # sources déjà sur le serveur
#
#  Options :
#    --lock FICHIER    jeu de versions   (défaut : setup/locks/iic-2025.12.lock)
#    --config FICHIER  configuration     (défaut : setup/config/<mode>.conf)
#    --prefix DOSSIER  dossier d'installation (surcharge CRACK_PREFIX)
#    --src DOSSIER     dossier des sources    (surcharge CRACK_SRC_DIR)
#    --only a,b        n'installer que ces outils
#    --skip a,b        ne pas installer ces outils
#    --fetch-only      télécharger les sources seulement (pour préparer le CIME)
#    --jobs N          nombre de compilations en parallèle (défaut : auto)
#    --no-apt          ne pas toucher aux paquets système
#    --force           réinstaller même si déjà installé
#    --keep-build      garder les dossiers de compilation
#    -h, --help        cette aide
#
#  Outils : yosys slang verilator bender klayout openroad riscv
#
#  Après l'installation :   source ~/crack_natif/env.sh
#  puis par ex. :           klayout &      openroad -gui &      yosys -V
# =============================================================================

# --- Garde-fou : refuser d'être sourcé (avant set -e, qui toucherait ton shell)
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    echo "Ce script doit être exécuté avec 'bash', pas 'source'." >&2
    return 1
fi

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALL_TOOLS=(yosys slang verilator bender klayout openroad riscv)

usage() { sed -n '3,29p' "$0" | sed 's/^# \{0,1\}//'; }

# =============================================================================
#  1. Arguments
# =============================================================================
MODE=""
LOCK_FILE="$SCRIPT_DIR/locks/iic-2025.12.lock"
CONFIG_FILE=""
ONLY=""
SKIP=""
FETCH_ONLY=0
FORCE=0
KEEP_BUILD=0
NO_APT=0
JOBS=""

while (($#)); do
    case "$1" in
        internet|cime) MODE="$1" ;;
        --lock)        LOCK_FILE="$(realpath "$2")"; shift ;;
        --config)      CONFIG_FILE="$(realpath "$2")"; shift ;;
        --prefix)      export CRACK_PREFIX="$2"; shift ;;
        --src)         export CRACK_SRC_DIR="$2"; shift ;;
        --only)        ONLY="$2"; shift ;;
        --skip)        SKIP="$2"; shift ;;
        --fetch-only)  FETCH_ONLY=1 ;;
        --jobs)        JOBS="$2"; shift ;;
        --no-apt)      NO_APT=1 ;;
        --force)       FORCE=1 ;;
        --keep-build)  KEEP_BUILD=1 ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "Argument inconnu : $1 (voir --help)" >&2; exit 1 ;;
    esac
    shift
done

[[ -n "$MODE" ]] || { usage; echo; echo "Précise le mode : internet ou cime." >&2; exit 1; }
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/$MODE.conf}"
[[ -f "$CONFIG_FILE" ]] || { echo "Configuration introuvable : $CONFIG_FILE" >&2; exit 1; }
[[ -f "$LOCK_FILE"   ]] || { echo "Fichier de versions introuvable : $LOCK_FILE" >&2; exit 1; }

# shellcheck source=SCRIPTDIR/config/internet.conf
source "$CONFIG_FILE"
# shellcheck source=SCRIPTDIR/locks/iic-2025.12.lock
source "$LOCK_FILE"
: "${LOCK_NAME:?LOCK_NAME manquant dans $LOCK_FILE}"
: "${CRACK_PREFIX:?CRACK_PREFIX manquant dans $CONFIG_FILE}"
: "${CRACK_SRC_DIR:?CRACK_SRC_DIR manquant dans $CONFIG_FILE}"
CRACK_FETCH="${CRACK_FETCH:-0}"
CRACK_APT="${CRACK_APT:-auto}"
((NO_APT)) && CRACK_APT=skip

if ((FETCH_ONLY)) && [[ "$CRACK_FETCH" != 1 ]]; then
    echo "--fetch-only demande un mode avec téléchargement (internet)." >&2; exit 1
fi
if [[ "$CRACK_PREFIX" == /chemin/absolu/* || "$CRACK_SRC_DIR" == /chemin/absolu/* ]]; then
    echo "Les chemins de $CONFIG_FILE n'ont pas été adaptés (CRACK_PREFIX / CRACK_SRC_DIR)." >&2
    exit 1
fi

# Outils sélectionnés
in_list() { [[ ",$2," == *",$1,"* ]]; }
for t in ${ONLY//,/ } ${SKIP//,/ }; do
    in_list "$t" "$(IFS=,; echo "${ALL_TOOLS[*]}")" || { echo "Outil inconnu : $t" >&2; exit 1; }
done
SELECTED=()
for t in "${ALL_TOOLS[@]}"; do
    [[ -n "$ONLY" ]] && ! in_list "$t" "$ONLY" && continue
    [[ -n "$SKIP" ]] && in_list "$t" "$SKIP" && continue
    SELECTED+=("$t")
done
((${#SELECTED[@]})) || { echo "Aucun outil sélectionné." >&2; exit 1; }

# =============================================================================
#  2. Dossiers, logs, affichage
# =============================================================================
TOOLS_DIR="$CRACK_PREFIX/tools"
DEPS_DIR="$CRACK_PREFIX/deps/$LOCK_NAME"
BUILD_DIR="$CRACK_PREFIX/build"
STAMP="$(date +%Y%m%d_%H%M%S)"
LOG_DIR="$CRACK_PREFIX/logs/$STAMP"
mkdir -p "$TOOLS_DIR" "$BUILD_DIR" "$LOG_DIR" "$CRACK_SRC_DIR"
exec > >(tee -a "$LOG_DIR/install.log") 2>&1

info() { printf '\033[1;34m[INFO]\033[0m  %s\n' "$*"; }
ok()   { printf '\033[1;32m[ OK ]\033[0m  %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m  %s\n' "$*"; }
err()  { printf '\033[1;31m[ERR ]\033[0m  %s\n' "$*"; }
die()  { err "$*"; exit 1; }

# Les commits git (40 caractères) sont raccourcis à 9 pour les noms de dossiers
short_ref() { [[ "$1" =~ ^[0-9a-f]{40}$ ]] && echo "${1:0:9}" || echo "$1"; }
ref_of()    { local v="${1^^}_REF"; echo "${!v}"; }
tool_dir()  { echo "$TOOLS_DIR/$1/$(short_ref "$(ref_of "$1")")"; }
src_dir()   { echo "$CRACK_SRC_DIR/$1-$(short_ref "$2")"; }
marker_of() {
    if [[ "$1" == slang ]]; then
        echo "$(tool_dir yosys)/.crack_installed_slang-$(short_ref "$SLANG_REF")"
    else
        echo "$(tool_dir "$1")/.crack_installed"
    fi
}

# =============================================================================
#  3. Machine : ressources et vérifications
# =============================================================================
NPROC="$(nproc)"
MEM_GB="$(awk '/MemTotal/ {printf "%d", $2/1024/1024}' /proc/meminfo)"
# ~2 Go de RAM par compilation, ~3 Go pour les gros C++ (OpenROAD, KLayout, slang)
if [[ -z "$JOBS" ]]; then
    JOBS=$(( MEM_GB / 2 )); (( JOBS < 1 )) && JOBS=1; (( JOBS > NPROC )) && JOBS=$NPROC
    HEAVY_JOBS=$(( MEM_GB / 3 )); (( HEAVY_JOBS < 1 )) && HEAVY_JOBS=1; (( HEAVY_JOBS > NPROC )) && HEAVY_JOBS=$NPROC
else
    HEAVY_JOBS="$JOBS"
fi

info "CRACK - installation native"
info "Mode         : $MODE ($CONFIG_FILE)"
info "Versions     : $LOCK_NAME - $LOCK_DESC"
info "Installation : $CRACK_PREFIX"
info "Sources      : $CRACK_SRC_DIR"
info "Outils       : ${SELECTED[*]}"
info "Machine      : $NPROC cœurs, ${MEM_GB} Go RAM -> -j$JOBS (gros C++ : -j$HEAVY_JOBS)"
info "Logs         : $LOG_DIR"

if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    info "Système      : ${PRETTY_NAME:-inconnu}"
    [[ "${ID:-}" == ubuntu && "${VERSION_ID:-}" == 24.04 ]] \
        || warn "Script testé sur Ubuntu 24.04 uniquement : des paquets peuvent différer."
fi
[[ $EUID -eq 0 ]] && warn "Lancé en root : l'installation appartiendra à root."

AVAIL_GB="$(df -BG --output=avail "$CRACK_PREFIX" | tail -1 | tr -dc '0-9')"
if ((FETCH_ONLY)); then NEED_GB=10; else NEED_GB=40; fi
if (( AVAIL_GB < NEED_GB )); then
    warn "Seulement ${AVAIL_GB} Go libres sur $CRACK_PREFIX (${NEED_GB} Go conseillés)."
fi

# =============================================================================
#  4. Paquets système (apt)
# =============================================================================
APT_PKGS=(
    # base de compilation
    build-essential git curl wget ca-certificates xz-utils unzip bzip2 pkg-config
    cmake ninja-build autoconf automake libtool bison flex gawk bc patchutils
    texinfo help2man perl perl-doc time ccache
    # langages et bibliothèques
    python3 python3-dev python3-pip python3-venv ruby ruby-dev
    tcl-dev tk-dev tcllib tcl-tclreadline swig
    libreadline-dev libffi-dev zlib1g-dev libbz2-dev liblzma-dev libzstd-dev
    libboost-all-dev libeigen3-dev libgoogle-perftools-dev libfl-dev libyaml-cpp-dev
    libgmp-dev libmpfr-dev libmpc-dev libexpat1-dev libncurses-dev libssl-dev
    libcurl4-openssl-dev libgit2-dev libomp-dev
    # interfaces graphiques : Qt5 (OpenROAD) et Qt6 (KLayout)
    qtbase5-dev qtbase5-dev-tools libqt5charts5-dev libqt5svg5-dev
    qt6-base-dev qt6-base-dev-tools qmake6 qt6-tools-dev qt6-tools-dev-tools
    qt6-svg-dev qt6-multimedia-dev qt6-5compat-dev qt6-charts-dev
    libgl1-mesa-dev libglu1-mesa-dev libx11-dev
    # affichage à distance (ssh -X) et visualisation
    xauth graphviz xdot
)

apt_step() {
    if [[ "$CRACK_APT" == skip ]]; then
        info "Paquets système : ignorés (--no-apt / CRACK_APT=skip)."
        return 0
    fi
    if ! command -v dpkg-query >/dev/null; then
        warn "Pas de dpkg (système non Debian/Ubuntu) : dépendances non vérifiées."
        return 0
    fi
    local missing=() p
    for p in "${APT_PKGS[@]}"; do
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || missing+=("$p")
    done
    if ((${#missing[@]} == 0)); then
        ok "Paquets système : tous présents."
        return 0
    fi
    info "Paquets système manquants (${#missing[@]}) : ${missing[*]}"

    if [[ "$CRACK_APT" == auto ]] && { sudo -n true 2>/dev/null || sudo -v; }; then
        # Le proxy éventuel est transmis explicitement (sudo efface ces variables)
        local penv=()
        [[ -n "${http_proxy:-${HTTP_PROXY:-}}" ]] && penv+=("http_proxy=${http_proxy:-$HTTP_PROXY}")
        [[ -n "${https_proxy:-${HTTPS_PROXY:-}}" ]] && penv+=("https_proxy=${https_proxy:-$HTTPS_PROXY}")
        sudo env DEBIAN_FRONTEND=noninteractive "${penv[@]}" apt-get update
        sudo env DEBIAN_FRONTEND=noninteractive "${penv[@]}" apt-get install -y --no-install-recommends "${missing[@]}"
        ok "Paquets système installés."
    else
        warn "Pas d'installation apt possible (mode '$CRACK_APT' ou pas de sudo)."
        warn "Commande à faire passer à l'administrateur :"
        warn "  sudo apt-get install -y ${missing[*]}"
        warn "On continue : la compilation échouera si une dépendance manque vraiment."
    fi
}

# =============================================================================
#  5. Récupération des sources
# =============================================================================
# fetch_git <nom> <dépôt> <ref> <sous-modules : none | all | "liste a b c">
fetch_git() {
    local name="$1" repo="$2" ref="$3" subs="$4"
    local dst; dst="$(src_dir "$name" "$ref")"
    if [[ -f "$dst/.crack_fetched" ]]; then
        echo "Déjà présent : $dst"; return 0
    fi
    if [[ "$CRACK_FETCH" != 1 ]]; then
        echo "ERREUR : sources absentes : $dst"
        echo "Prépare-les sur une machine avec Internet (install_native.sh internet --fetch-only)"
        echo "puis copie-les dans $CRACK_SRC_DIR."
        return 1
    fi
    echo "Clonage de $repo @ $ref -> $dst"
    rm -rf "$dst.tmp"
    git clone --filter=blob:none --no-checkout "$repo" "$dst.tmp"
    git -C "$dst.tmp" -c advice.detachedHead=false checkout -q "$ref"
    case "$subs" in
        none) ;;
        all)  git -C "$dst.tmp" submodule update --init --recursive --depth 1 \
                || git -C "$dst.tmp" submodule update --init --recursive ;;
        *)    # shellcheck disable=SC2086
              git -C "$dst.tmp" submodule update --init --depth 1 $subs ;;
    esac
    git -C "$dst.tmp" log -1 --format='%H %cd' > "$dst.tmp/.crack_fetched"
    rm -rf "$dst"; mv "$dst.tmp" "$dst"
}

# fetch_url <nom> <ref> <url>  -> fichier dans <src>/<nom>-<ref>/
fetch_url() {
    local name="$1" ref="$2" url="$3"
    local dst; dst="$(src_dir "$name" "$ref")"
    local file; file="$dst/$(basename "$url")"
    if [[ -f "$dst/.crack_fetched" && -f "$file" ]]; then
        echo "Déjà présent : $file"; return 0
    fi
    if [[ "$CRACK_FETCH" != 1 ]]; then
        echo "ERREUR : fichier absent : $file"; return 1
    fi
    echo "Téléchargement de $url"
    mkdir -p "$dst"
    curl -fL --retry 3 --retry-delay 5 -o "$file.tmp" "$url"
    mv "$file.tmp" "$file"
    sha256sum "$file" > "$dst/.crack_fetched"
}

fetch_yosys()     { fetch_git yosys       "$YOSYS_REPO"     "$YOSYS_REF"     all; }
fetch_slang()     { fetch_git yosys-slang "$SLANG_REPO"     "$SLANG_REF"     all; }
fetch_verilator() { fetch_git verilator   "$VERILATOR_REPO" "$VERILATOR_REF" none; }
fetch_bender()    { fetch_url bender      "$BENDER_REF"     "$BENDER_URL"; }
fetch_klayout()   { fetch_git klayout     "$KLAYOUT_REPO"   "$KLAYOUT_REF"   none; }
fetch_riscv()     { fetch_git riscv-gnu-toolchain "$RISCV_REPO" "$RISCV_REF" "$RISCV_SUBMODULES"; }
fetch_openroad() {
    fetch_git openroad   "$OPENROAD_REPO" "$OPENROAD_REF" all
    fetch_url or-tools   "$ORTOOLS_REF"   "$ORTOOLS_URL"
    fetch_git cudd       "$CUDD_REPO"     "$CUDD_REF"     none
    fetch_git lemon      "$LEMON_REPO"    "$LEMON_REF"    none
    fetch_git spdlog     "$SPDLOG_REPO"   "$SPDLOG_REF"   none
    fetch_git googletest "$GTEST_REPO"    "$GTEST_REF"    none
}

# =============================================================================
#  6. Compilation / installation de chaque outil
#     (chaque fonction tourne dans un sous-shell "set -e", sortie dans son log)
# =============================================================================
# Copie des sources dans un dossier de compilation propre : le cache reste intact
fresh_copy() {  # fresh_copy <src> <build>
    rm -rf "$2"; mkdir -p "$(dirname "$2")"; cp -a "$1" "$2"
}

build_yosys() {
    local src dst b
    src="$(src_dir yosys "$YOSYS_REF")"; dst="$(tool_dir yosys)"; b="$BUILD_DIR/yosys"
    fresh_copy "$src" "$b"; rm -rf "$dst"; cd "$b"
    # Mêmes options que le conteneur, sans pyosys (non utilisé par Croc)
    make -j"$JOBS" PREFIX="$dst" CONFIG=gcc ENABLE_PYOSYS=0
    make install   PREFIX="$dst" CONFIG=gcc ENABLE_PYOSYS=0
    "$dst/bin/yosys" -V
}

build_slang() {
    local src ydst b
    src="$(src_dir yosys-slang "$SLANG_REF")"; ydst="$(tool_dir yosys)"; b="$BUILD_DIR/yosys-slang"
    [[ -x "$ydst/bin/yosys-config" ]] || { echo "Yosys doit être installé avant yosys-slang."; return 1; }
    fresh_copy "$src" "$b"; cd "$b"
    PATH="$ydst/bin:$PATH" make -j"$HEAVY_JOBS"
    install -D -m 755 build/slang.so "$ydst/share/yosys/plugins/slang.so"
    "$ydst/bin/yosys" -q -p "plugin -i slang; help read_slang" >/dev/null
    echo "Plugin slang chargé correctement dans Yosys."
}

build_verilator() {
    local src dst b
    src="$(src_dir verilator "$VERILATOR_REF")"; dst="$(tool_dir verilator)"; b="$BUILD_DIR/verilator"
    fresh_copy "$src" "$b"; rm -rf "$dst"; cd "$b"
    unset VERILATOR_ROOT
    autoconf
    ./configure --prefix="$dst"
    make -j"$JOBS"
    make install
    find "$dst" -type f -executable -exec strip {} \; 2>/dev/null || true
    "$dst/bin/verilator" --version
}

build_bender() {
    local src dst tmp
    src="$(src_dir bender "$BENDER_REF")"; dst="$(tool_dir bender)"; tmp="$BUILD_DIR/bender"
    rm -rf "$tmp" "$dst"; mkdir -p "$tmp"
    tar -xzf "$src/$(basename "$BENDER_URL")" -C "$tmp"
    install -D -m 755 "$(find "$tmp" -type f -name bender | head -1)" "$dst/bin/bender"
    "$dst/bin/bender" --version
}

build_klayout() {
    local src dst b
    src="$(src_dir klayout "$KLAYOUT_REF")"; dst="$(tool_dir klayout)"; b="$BUILD_DIR/klayout"
    fresh_copy "$src" "$b"; rm -rf "$dst"; mkdir -p "$dst"; cd "$b"
    # Comme le conteneur : Qt6 + liaisons Qt (nécessaires au DRC/LVS)
    ./build.sh -qmake qmake6 -j "$HEAVY_JOBS" -prefix "$dst" -build "$b/_build"
    LD_LIBRARY_PATH="$dst" QT_QPA_PLATFORM=offscreen "$dst/klayout" -v
    PYTHONPATH="$dst/pymod" LD_LIBRARY_PATH="$dst" python3 -c "import klayout.db; print('module python klayout.db OK')"
}

build_openroad_deps() {
    local d
    mkdir -p "$DEPS_DIR"
    if [[ ! -f "$DEPS_DIR/.crack_or-tools" ]]; then
        echo "=== or-tools $ORTOOLS_REF (binaire officiel)"
        tar -xzf "$(src_dir or-tools "$ORTOOLS_REF")/$(basename "$ORTOOLS_URL")" -C "$DEPS_DIR" --strip-components=1
        touch "$DEPS_DIR/.crack_or-tools"
    fi
    if [[ ! -f "$DEPS_DIR/.crack_cudd" ]]; then
        echo "=== cudd $CUDD_REF"
        d="$BUILD_DIR/deps-cudd"; fresh_copy "$(src_dir cudd "$CUDD_REF")" "$d"
        (cd "$d" && autoreconf -fi && ./configure --prefix="$DEPS_DIR" && make -j"$JOBS" install)
        touch "$DEPS_DIR/.crack_cudd"
    fi
    if [[ ! -f "$DEPS_DIR/.crack_lemon" ]]; then
        echo "=== lemon $LEMON_REF"
        d="$BUILD_DIR/deps-lemon"; rm -rf "$d"
        cmake -S "$(src_dir lemon "$LEMON_REF")" -B "$d" -DCMAKE_INSTALL_PREFIX="$DEPS_DIR" \
            -DLEMON_ENABLE_GLPK=NO -DLEMON_ENABLE_COIN=NO -DLEMON_ENABLE_ILOG=NO
        cmake --build "$d" -j "$JOBS" --target install
        touch "$DEPS_DIR/.crack_lemon"
    fi
    if [[ ! -f "$DEPS_DIR/.crack_spdlog" ]]; then
        echo "=== spdlog $SPDLOG_REF"
        d="$BUILD_DIR/deps-spdlog"; rm -rf "$d"
        cmake -S "$(src_dir spdlog "$SPDLOG_REF")" -B "$d" -DCMAKE_INSTALL_PREFIX="$DEPS_DIR" \
            -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DSPDLOG_BUILD_EXAMPLE=OFF
        cmake --build "$d" -j "$JOBS" --target install
        touch "$DEPS_DIR/.crack_spdlog"
    fi
    if [[ ! -f "$DEPS_DIR/.crack_gtest" ]]; then
        echo "=== googletest $GTEST_REF"
        d="$BUILD_DIR/deps-gtest"; rm -rf "$d"
        cmake -S "$(src_dir googletest "$GTEST_REF")" -B "$d" -DCMAKE_INSTALL_PREFIX="$DEPS_DIR"
        cmake --build "$d" -j "$JOBS" --target install
        touch "$DEPS_DIR/.crack_gtest"
    fi
}

build_openroad() {
    local src dst b
    src="$(src_dir openroad "$OPENROAD_REF")"; dst="$(tool_dir openroad)"; b="$BUILD_DIR/openroad"
    build_openroad_deps
    echo "=== OpenROAD $OPENROAD_REF"
    rm -rf "$b" "$dst"
    # Mêmes options que le conteneur ; les dépendances sont cherchées dans DEPS_DIR
    cmake -S "$src" -B "$b" \
        -DCMAKE_INSTALL_PREFIX="$dst" \
        -DCMAKE_BUILD_TYPE=Release \
        -DUSE_SYSTEM_BOOST=ON \
        -DENABLE_TESTS=OFF \
        -DBUILD_GUI=ON \
        -DCMAKE_PREFIX_PATH="$DEPS_DIR" \
        -DCMAKE_INSTALL_RPATH="$DEPS_DIR/lib" \
        -DCMAKE_INSTALL_RPATH_USE_LINK_PATH=ON
    cmake --build "$b" -j "$HEAVY_JOBS"
    cmake --install "$b"
    LD_LIBRARY_PATH="$DEPS_DIR/lib" QT_QPA_PLATFORM=offscreen "$dst/bin/openroad" -version
}

build_riscv() {
    local src dst b
    src="$(src_dir riscv-gnu-toolchain "$RISCV_REF")"; dst="$(tool_dir riscv)"; b="$BUILD_DIR/riscv"
    fresh_copy "$src" "$b"; rm -rf "$dst"; mkdir -p "$b/build"; cd "$b/build"
    # Mêmes multilibs et options que le conteneur
    ../configure --enable-multilib --with-multilib-generator="$RISCV_MULTILIB" --prefix="$dst"
    make ASFLAGS="-Os -g0" CFLAGS="-Os -g0" CXXFLAGS="-Os -g0" LDFLAGS="-Wl,-s" -j"$JOBS"
    find "$dst" -type f -executable -exec strip {} \; 2>/dev/null || true
    "$dst/bin/riscv64-unknown-elf-gcc" --version
    # Test : compilation pour le cœur de Croc (rv32i_zicsr / ilp32)
    echo 'int main(void){return 0;}' > "$b/t.c"
    "$dst/bin/riscv64-unknown-elf-gcc" -march=rv32i_zicsr -mabi=ilp32 -O2 -c "$b/t.c" -o "$b/t.o"
    echo "Compilation rv32i_zicsr OK"
}

# =============================================================================
#  7. Exécution d'une étape avec log et chronométrage
# =============================================================================
FAILED=()
SUMMARY=()
STEP_RC=0

# run_step <étiquette> <fonction> : résultat dans STEP_RC.
# À appeler comme une commande simple (jamais dans un if / || / &&) :
# sinon bash désactive le "set -e" du sous-shell et une erreur passerait inaperçue.
run_step() {
    local label="$1" fn="$2" log="$LOG_DIR/$1.log" t0=$SECONDS
    info "$label ... (log : $log)"
    set +e
    ( set -euo pipefail; "$fn" ) >"$log" 2>&1
    STEP_RC=$?
    set -e
    local dt=$(( (SECONDS - t0) / 60 ))
    if ((STEP_RC != 0)); then
        err "$label : ÉCHEC après ${dt} min. Fin du log :"
        tail -n 40 "$log" | sed 's/^/        /'
        FAILED+=("$label")
        SUMMARY+=("$(printf '%-22s ÉCHEC   %4s min' "$label" "$dt")")
    else
        ok "$label : terminé en ${dt} min"
        SUMMARY+=("$(printf '%-22s OK      %4s min' "$label" "$dt")")
    fi
}

# =============================================================================
#  8. Fichier d'environnement et fichier de versions
# =============================================================================
write_env() {
    local envf="$CRACK_PREFIX/env-$LOCK_NAME.sh" t
    {
        echo "# CRACK - environnement des outils natifs ($LOCK_NAME)"
        echo "# Généré le $(date -Iseconds) par setup/install_native.sh"
        echo "# Usage : source $CRACK_PREFIX/env.sh"
        echo
        echo "_crack_add() { local v=\"\$1\" d=\"\$2\"; case \":\${!v:-}:\" in *\":\$d:\"*) ;; *) export \"\$v=\$d\${!v:+:\${!v}}\" ;; esac; }"
        echo "export CRACK_NATIF_ROOT=\"$CRACK_PREFIX\""
        echo "export CRACK_NATIF_LOCK=\"$LOCK_NAME\""
        for t in "${ALL_TOOLS[@]}"; do
            [[ -f "$(marker_of "$t")" ]] || continue
            case "$t" in
                yosys)     echo "_crack_add PATH \"$(tool_dir yosys)/bin\"" ;;
                verilator) echo "_crack_add PATH \"$(tool_dir verilator)/bin\"" ;;
                bender)    echo "_crack_add PATH \"$(tool_dir bender)/bin\"" ;;
                riscv)     echo "_crack_add PATH \"$(tool_dir riscv)/bin\"" ;;
                klayout)   echo "_crack_add PATH \"$(tool_dir klayout)\""
                           echo "_crack_add LD_LIBRARY_PATH \"$(tool_dir klayout)\""
                           echo "_crack_add PYTHONPATH \"$(tool_dir klayout)/pymod\"" ;;
                openroad)  echo "_crack_add PATH \"$(tool_dir openroad)/bin\""
                           echo "_crack_add LD_LIBRARY_PATH \"$DEPS_DIR/lib\"" ;;
            esac
        done
        echo "unset -f _crack_add"
        echo "[[ -z \"\${CRACK_QUIET:-}\" ]] && echo \"[CRACK] Outils natifs chargés ($LOCK_NAME)\""
        echo "true"
    } > "$envf"
    ln -sfn "$(basename "$envf")" "$CRACK_PREFIX/env.sh"
    ok "Environnement : $CRACK_PREFIX/env.sh -> $(basename "$envf")"
}

write_versions() {
    local vf="$CRACK_PREFIX/versions-$LOCK_NAME.txt"
    (
        set +eu
        export CRACK_QUIET=1 QT_QPA_PLATFORM=offscreen
        # shellcheck disable=SC1091
        source "$CRACK_PREFIX/env.sh"
        echo "# CRACK - versions de l'environnement natif"
        echo "date       : $(date -Iseconds)"
        echo "host       : $(hostname)"
        echo "os         : $(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-?}")"
        echo "lock       : $LOCK_NAME ($LOCK_DESC)"
        echo "script     : $(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || echo 'hors git')"
        echo "yosys      : $(yosys -V 2>/dev/null || echo 'non installé')"
        echo "yosys-slang: $([[ -f "$(marker_of slang)" ]] && echo "$SLANG_REF" || echo 'non installé')"
        echo "openroad   : $(openroad -version 2>/dev/null | tail -1 || echo 'non installé')"
        echo "klayout    : $(klayout -v 2>/dev/null || echo 'non installé')"
        echo "verilator  : $(verilator --version 2>/dev/null || echo 'non installé')"
        echo "bender     : $(bender --version 2>/dev/null || echo 'non installé')"
        echo "riscv-gcc  : $(riscv64-unknown-elf-gcc --version 2>/dev/null | head -1 || echo 'non installé')"
    ) > "$vf"
    cp "$vf" "$SCRIPT_DIR/versions_native.txt" 2>/dev/null || true
    ok "Versions : $vf"
    sed 's/^/        /' "$vf"
}

# =============================================================================
#  9. Déroulement
# =============================================================================
T_START=$SECONDS

# 9.1 Paquets système (git/curl suffisent pour --fetch-only)
if ((FETCH_ONLY)); then
    for c in git curl; do command -v "$c" >/dev/null || die "$c est nécessaire."; done
else
    apt_step
fi

# 9.2 Sources (tout est récupéré avant de compiler : les erreurs réseau sortent tôt)
for t in "${SELECTED[@]}"; do
    if ((FORCE == 0)) && ((FETCH_ONLY == 0)) && [[ -f "$(marker_of "$t")" ]]; then
        continue   # déjà installé : sources inutiles
    fi
    run_step "sources-$t" "fetch_$t"
done

if ((FETCH_ONLY)); then
    echo
    if ((${#FAILED[@]})); then die "Échec du téléchargement : ${FAILED[*]}"; fi
    ok "Sources prêtes dans $CRACK_SRC_DIR ($(du -sh "$CRACK_SRC_DIR" | cut -f1))."
    info "Pour le CIME : copier ce dossier (ex. rsync -a $CRACK_SRC_DIR/ <serveur>:<chemin>/)"
    info "puis indiquer <chemin> dans CRACK_SRC_DIR de setup/config/cime.conf."
    exit 0
fi

if ((${#FAILED[@]})); then
    die "Sources manquantes pour : ${FAILED[*]} (voir les logs ci-dessus)."
fi

# 9.3 Compilation
for t in "${SELECTED[@]}"; do
    if ((FORCE == 0)) && [[ -f "$(marker_of "$t")" ]]; then
        ok "$t : déjà installé ($(short_ref "$(ref_of "$t")")), ignoré (--force pour réinstaller)."
        continue
    fi
    run_step "$t" "build_$t"
    if ((STEP_RC == 0)); then
        echo "$LOCK_NAME $(ref_of "$t") $(date -Iseconds)" > "$(marker_of "$t")"
    fi
done

# 9.4 Environnement, versions, nettoyage
write_env
write_versions
if ((${#FAILED[@]} == 0)) && ((KEEP_BUILD == 0)); then
    rm -rf "$BUILD_DIR"
    info "Dossiers de compilation supprimés (--keep-build pour les garder)."
fi

echo
info "Récapitulatif ($(( (SECONDS - T_START) / 60 )) min au total) :"
for l in "${SUMMARY[@]}"; do echo "        $l"; done
echo
if ((${#FAILED[@]})); then
    err "Étapes en échec : ${FAILED[*]}"
    err "Logs : $LOG_DIR  (relancer le script ne refait que ce qui manque)"
    exit 1
fi
ok "Installation terminée."
info "Pour utiliser les outils :  source $CRACK_PREFIX/env.sh"
info "Puis par exemple       :  klayout &    openroad -gui &    yosys -V"
