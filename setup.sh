#!/usr/bin/env bash
set -euo pipefail

if [[ $EUID -eq 0 ]]; then
    echo "[!] Do NOT run this script with sudo."
    echo "    Just execute ./setup.sh as your normal user; it will prompt for your sudo password when needed."
    exit 1
fi

TMPDIR="$(mktemp -d)"
SPIN_PID=""
cleanup() {
    if [[ -n "$SPIN_PID" ]]; then
        kill "$SPIN_PID" 2>/dev/null || true
        printf '\r\033[K' >&2
    fi
    tput cnorm 2>/dev/null || true
    rm -rf "$TMPDIR"
}
trap cleanup EXIT

SPIN_FRAMES=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)

spin() {
    local msg="$1"; shift
    if [[ ! -t 2 ]]; then
        "$@"
        return
    fi

    local log="$TMPDIR/spin.$RANDOM.log"
    local start=$SECONDS i=0 rc=0
    "$@" >"$log" 2>&1 &
    SPIN_PID=$!
    tput civis 2>/dev/null || true
    while kill -0 "$SPIN_PID" 2>/dev/null; do
        local t=$((SECONDS - start))
        printf '\r\033[K\033[36m%s\033[0m %s \033[2m(%dm%02ds)\033[0m' \
            "${SPIN_FRAMES[i++ % ${#SPIN_FRAMES[@]}]}" "$msg" $((t / 60)) $((t % 60)) >&2
        sleep 0.1
    done
    wait "$SPIN_PID" || rc=$?
    SPIN_PID=""
    printf '\r\033[K' >&2
    tput cnorm 2>/dev/null || true

    if (( rc != 0 )); then
        echo "[!] Failed: $msg (exit $rc)" >&2
        cat "$log" >&2
    fi
    return "$rc"
}

_apt_lock_holder() {
    local pid
    for pid in $(pgrep -x 'unattended-upgr|apt|apt-get|aptitude|dpkg|apt.systemd.dai' 2>/dev/null); do
        grep -qs 'unattended-upgrade-shutdown' "/proc/$pid/cmdline" && continue
        cat "/proc/$pid/comm" 2>/dev/null && return 0
    done
    return 0
}

apt_get() {
    sudo -v

    local holder msg="apt-get $1"
    holder="$(_apt_lock_holder)"
    if [[ -n "$holder" ]]; then
        echo "[!] Another package manager is running ($holder) and holds the apt lock." >&2
        echo "    Waiting up to 10 min for it to finish. Do NOT kill it mid-upgrade." >&2
        echo "    Watch progress: tail -f /var/log/unattended-upgrades/unattended-upgrades-dpkg.log" >&2
        msg="Waiting for apt lock ($holder), then apt-get $1"
    fi

    spin "$msg" sudo apt-get -o DPkg::Lock::Timeout=600 "$@"
}

add_fish_ppa() {
    [[ -r /etc/os-release ]] || return 0
    local ID=""
    ID="$(. /etc/os-release && echo "${ID:-}")"
    [[ "$ID" == "ubuntu" ]] || return 0

    if grep -rqs 'fish-shell/release-4' /etc/apt/sources.list /etc/apt/sources.list.d/; then
        echo "[+] fish 4.x PPA already configured – skipping"
        return 0
    fi

    echo "[+] Adding fish 4.x PPA (ppa:fish-shell/release-4)"
    command -v add-apt-repository >/dev/null 2>&1 \
        || apt_get install -y --no-install-recommends software-properties-common >/dev/null
    sudo -v
    spin "Adding ppa:fish-shell/release-4" sudo add-apt-repository -y -n ppa:fish-shell/release-4
}

install_apt_packages() {
    add_fish_ppa
    echo "[+] Installing apt packages"
    apt_get update -qq
    apt_get install -y --no-install-recommends \
        ca-certificates curl wget gnupg git \
        cmake gcc pkg-config fish fontconfig libfontconfig1-dev \
        unzip p7zip-full tmux plocate libnotify4 libsecret-1-0 \
        fzf zoxide bat fd-find ripgrep btop >/dev/null
}

_apt_has() {
    apt-cache policy "$1" 2>/dev/null | grep -q 'Candidate: [^(]'
}

install_eza() {
    local VERSION="v0.20.0"
    if command -v eza >/dev/null 2>&1; then
        echo "[+] eza already installed – skipping"
        return 0
    fi
    if _apt_has eza; then
        echo "[+] Installing eza via apt"
        apt_get install -y --no-install-recommends eza >/dev/null
        return 0
    fi
    echo "[+] Installing eza (pinned ${VERSION}) from GitHub"
    local TGZ="$TMPDIR/eza.tar.gz"
    curl -fsSL "https://github.com/eza-community/eza/releases/download/${VERSION}/eza_x86_64-unknown-linux-gnu.tar.gz" -o "$TGZ"
    tar -xzf "$TGZ" -C "$TMPDIR" ./eza
    sudo install -m 0755 "$TMPDIR/eza" /usr/local/bin/eza
}

install_delta() {
    local VERSION="0.18.2"
    if command -v delta >/dev/null 2>&1; then
        echo "[+] delta already installed – skipping"
        return 0
    fi
    if _apt_has git-delta; then
        echo "[+] Installing delta via apt"
        apt_get install -y --no-install-recommends git-delta >/dev/null
        return 0
    fi
    echo "[+] Installing delta (pinned ${VERSION}) from GitHub"
    local DEB="$TMPDIR/git-delta.deb"
    wget -q "https://github.com/dandavison/delta/releases/download/${VERSION}/git-delta_${VERSION}_amd64.deb" -O "$DEB"
    apt_get install -y "$DEB" >/dev/null
}

install_cargo() {
    export PATH="$HOME/.cargo/bin:$PATH"
    if command -v rustup >/dev/null 2>&1; then
        echo "[+] rustup found – updating stable toolchain"
        spin "Updating Rust stable toolchain" rustup update stable
        return 0
    fi
    if command -v cargo >/dev/null 2>&1; then
        echo "[!] cargo found but not managed by rustup ($(rustc --version 2>/dev/null))."
        echo "    If 'cargo install' fails on rustc version, remove it and install via rustup."
        return 0
    fi
    echo "[+] Installing Rust toolchain via rustup"
    spin "Installing Rust toolchain" sh -c \
        "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --no-modify-path"
}

install_just() {
    if [[ -x "$HOME/.cargo/bin/just" ]]; then
        echo "[+] just already installed – skipping"
        return 0
    fi
    echo "[+] Installing just via cargo"
    spin "Compiling just (cargo install)" cargo install --locked just
}

configure_just_completions() {
    command -v just >/dev/null 2>&1 || return 0
    if command -v fish >/dev/null 2>&1; then
        mkdir -p ~/.config/fish/completions
        just --completions fish > ~/.config/fish/completions/just.fish
        echo "[i] Installed just tab-completion for Fish"
    fi
}

install_obsidian() {
    echo "[+] Checking for Obsidian…"
    if command -v obsidian >/dev/null 2>&1; then
        echo "[+] Obsidian is already installed – skipping"
        return 0
    fi

    echo "[+] Installing Obsidian…"
    local DEB="$TMPDIR/obsidian_1.15.1_amd64.deb"
    wget -q "https://github.com/obsidianmd/obsidian-releases/releases/download/v1.15.1/obsidian_1.15.1_amd64.deb" -O "$DEB"

    apt_get install -y "$DEB" >/dev/null

    echo "[+] Verifying installation..."
    if ! command -v obsidian >/dev/null 2>&1; then
        echo "[!] Obsidian installation failed."
        return 1
    fi
}

install_docker() {
    echo "[+] Checking for Docker…"
    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        echo "[+] Docker & Compose already installed – skipping"
        return 0
    fi

    echo "[+] Installing Docker via get.docker.com"
    local INSTALLER="$TMPDIR/get-docker.sh"
    curl -fsSL https://get.docker.com -o "$INSTALLER" >/dev/null
    sudo -v
    spin "Running Docker installer" sudo sh "$INSTALLER"

    if ! groups "$USER" | grep -q '\bdocker\b'; then
        echo "[+] Adding $USER to docker group"
        sudo usermod -aG docker "$USER"
        ADDED_GROUP=true
    fi

    docker --version >/dev/null 2>&1 || true
    docker compose version >/dev/null 2>&1 || true

    if [[ "${ADDED_GROUP:-}" == true ]]; then
        echo "[i] You’re now in the ‘docker’ group."
        echo "    Log out & back in (or:  newgrp docker ) to activate it."
    fi
}

install_vscode() {
    echo "[+] Checking for VS Code…"
    if command -v code >/dev/null 2>&1; then
        echo "[+] VS Code is already installed – skipping"
        return 0
    fi

    echo "[+] Installing VS Code…"
    local DEB="$TMPDIR/vscode.deb"
    wget -q "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-x64" -O "$DEB"

    apt_get install -y "$DEB" >/dev/null

    echo "[+] Verifying installation..."
    if ! command -v code >/dev/null 2>&1; then
        echo "[!] VS Code installation failed."
        return 1
    fi

    echo "[+] VS Code installed successfully!"
    code --version || true
}

install_nerdfont() {
    echo "[+] Installing NerdFont"
    if compgen -G "/usr/share/fonts/firacode/*.ttf" >/dev/null; then
        echo "[+] NerdFont already installed – skipping"
        return 0
    fi

    local ZIP="$TMPDIR/firacode.zip"
    local OUT="$TMPDIR/firacode"

    wget -qO "$ZIP" "https://github.com/ryanoasis/nerd-fonts/releases/download/v3.4.0/FiraCode.zip"
    mkdir -p "$OUT"
    unzip -qq "$ZIP" -d "$OUT" '*.ttf'
    sudo mkdir -p /usr/share/fonts/firacode
    sudo mv "$OUT"/*.ttf /usr/share/fonts/firacode
    sudo fc-cache -s -f >/dev/null
}

install_starship() {
    local VERSION="v1.27.0"
    local ARCH="x86_64-unknown-linux-gnu"
    echo "[+] Checking for Starship (${VERSION})…"

    if command -v starship >/dev/null 2>&1; then
        if starship --version 2>/dev/null | grep -q "starship ${VERSION}"; then
            echo "[+] Starship already at ${VERSION} – skipping"
            return 0
        fi
    fi

    echo "[+] Installing Starship (pinned ${VERSION})"
    local TGZ="$TMPDIR/starship.tar.gz"

    curl -fsSL "https://github.com/starship/starship/releases/download/${VERSION}/starship-${ARCH}.tar.gz" -o "$TGZ"
    tar -xzf "$TGZ" -C "$TMPDIR" starship
    sudo install -m 0755 "$TMPDIR/starship" /usr/local/bin/starship

    starship --version >/dev/null
}

install_fastfetch() {
    local VERSION="2.71.0"
    if command -v fastfetch >/dev/null 2>&1; then
        echo "[+] fastfetch already installed – skipping"
        return 0
    fi

    echo "[+] Installing fastfetch (pinned ${VERSION})"
    local DEB="$TMPDIR/fastfetch.deb"
    wget -q "https://github.com/fastfetch-cli/fastfetch/releases/download/${VERSION}/fastfetch-linux-amd64.deb" -O "$DEB"
    apt_get install -y "$DEB" >/dev/null
}

install_powershell() {
    if [[ "${MATT_SKIP_POWERSHELL:-}" == "1" ]]; then
        echo "[i] MATT_SKIP_POWERSHELL=1: skipping PowerShell install"
        return 0
    fi

    if command -v pwsh >/dev/null 2>&1; then
        echo "[+] PowerShell (pwsh) already installed – skipping"
        return 0
    fi

    if [[ ! -r /etc/os-release ]]; then
        echo "[!] Cannot read /etc/os-release; skipping PowerShell install"
        return 0
    fi

    # shellcheck source=/dev/null
    source /etc/os-release
    if [[ "${ID:-}" != "ubuntu" ]]; then
        echo "[i] install_powershell: auto-install only supported on Ubuntu; install pwsh manually"
        return 0
    fi

    echo "[+] Installing PowerShell via packages.microsoft.com (Ubuntu ${VERSION_ID})"
    local MS_PKG="$TMPDIR/packages-microsoft-prod.deb"
    wget -q "https://packages.microsoft.com/config/ubuntu/${VERSION_ID}/packages-microsoft-prod.deb" -O "$MS_PKG"
    apt_get install -y "$MS_PKG" >/dev/null
    apt_get update -qq
    apt_get install -y powershell >/dev/null

    if ! command -v pwsh >/dev/null 2>&1; then
        echo "[!] pwsh not found after install"
        return 1
    fi
    pwsh --version || true
}

_write_uv_shell_completions() {
    local UV_BIN="$HOME/.local/bin/uv"
    local UVX_BIN="$HOME/.local/bin/uvx"
    [[ -x "$UV_BIN" ]] || return 0

    if command -v fish >/dev/null 2>&1; then
        mkdir -p ~/.config/fish/completions
        "$UV_BIN" generate-shell-completion fish > ~/.config/fish/completions/uv.fish
        if [[ -x "$UVX_BIN" ]]; then
            "$UVX_BIN" --generate-shell-completion fish > ~/.config/fish/completions/uvx.fish
        fi
        echo "[i] Installed uv/uvx tab‑completion for Fish"
    fi

    if command -v pwsh >/dev/null 2>&1; then
        mkdir -p ~/.config/powershell/completions
        "$UV_BIN" generate-shell-completion powershell > ~/.config/powershell/completions/uv.ps1
        if [[ -x "$UVX_BIN" ]]; then
            "$UVX_BIN" --generate-shell-completion powershell > ~/.config/powershell/completions/uvx.ps1
        fi
        echo "[i] Installed uv/uvx tab-completion for PowerShell"
    fi
}

install_uv() {
    echo "[+] Checking for uv…"

    if command -v uv >/dev/null 2>&1; then
        echo "[+] uv already installed – skipping"
        _write_uv_shell_completions
        return 0
    fi

    echo "[+] Installing uv via astral.sh"
    curl -LsSf https://astral.sh/uv/install.sh | UV_NO_MODIFY_PATH=1 sh >/dev/null

    local UV_BIN="$HOME/.local/bin/uv"
    echo "[+] uv installed to $UV_BIN"

    _write_uv_shell_completions
}

configure_tmux() {
    echo "[+] Configuring tmux"
    git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm 2>/dev/null || true
    cp ./tmux/.tmux.conf ~/.tmux.conf
    echo "[+] Remember: exit all sessions then press Ctrl-B I to install plugins"
}

configure_starship() {
    echo "[+] Configuring Starship prompt"
    mkdir -p ~/.config
    cp ./Starship/starship.toml ~/.config/starship.toml
}

configure_fish() {
    echo "[+] Configuring Fish"
    mkdir -p ~/.config/fish/conf.d ~/.config/fish/completions

    cp ./fish/config.fish ~/.config/fish/config.fish
    cp ./fish/dracula.fish ~/.config/fish/conf.d/
    cp ./fish/starship.fish ~/.config/fish/conf.d/starship.fish
}

configure_powershell() {
    if [[ "${MATT_SKIP_POWERSHELL:-}" == "1" ]]; then
        echo "[i] MATT_SKIP_POWERSHELL=1: skipping PowerShell profile copy"
        return 0
    fi

    echo "[+] Configuring PowerShell"
    if ! command -v pwsh >/dev/null 2>&1; then
        echo "[i] pwsh not found; skipping PowerShell profile copy"
        return 0
    fi

    mkdir -p ~/.config/powershell/completions
    cp ./powershell/Microsoft.PowerShell_profile.ps1 ~/.config/powershell/Microsoft.PowerShell_profile.ps1
}

configure_bashrc() {
    echo "[+] Configuring bashrc"
    cp ./bashrc/.bashrc ~/.bashrc
    echo "[i] bashrc updated. Restart your shell to load changes."
}

configure_fastfetch() {
    echo "[+] Configuring fastfetch"
    mkdir -p ~/.config/fastfetch
    cp ./fastfetch/config.jsonc ./fastfetch/snake.txt ~/.config/fastfetch/
}

configure_git_delta() {
    command -v delta >/dev/null 2>&1 || return 0
    echo "[+] Configuring git to page through delta"
    git config --global core.pager delta
    git config --global interactive.diffFilter "delta --color-only"
    git config --global delta.navigate true
    git config --global delta.syntax-theme Dracula
}

configure_vscode() {
    echo "[+] Configuring VS Code"

    if ! command -v code >/dev/null 2>&1; then
        echo "[i] VS Code not installed; skipping VS Code config"
        return 0
    fi

    local VSC_USER_DIR="$HOME/.config/Code/User"
    mkdir -p "$VSC_USER_DIR"
    mkdir -p "$VSC_USER_DIR/snippets"

    if [[ -f ./vscode/settings.json ]]; then
        cp ./vscode/settings.json "$VSC_USER_DIR/settings.json"
    fi

    if [[ -f ./vscode/keybindings.json ]]; then
        cp ./vscode/keybindings.json "$VSC_USER_DIR/keybindings.json"
    fi

    if [[ -d ./vscode/snippets ]]; then
        cp -r ./vscode/snippets/. "$VSC_USER_DIR/snippets/"
    fi

    if [[ -f ./vscode/extensions.txt ]]; then
        echo "[+] VS Code extensions (from vscode/extensions.txt)"
        declare -A vscode_installed=()
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ -z "$line" ]] && continue
            vscode_installed["${line,,}"]=1
        done < <(code --list-extensions 2>/dev/null || true)

        while IFS= read -r ext; do
            [[ -z "$ext" ]] && continue
            ext="${ext%%#*}"
            ext="${ext#"${ext%%[![:space:]]*}"}"
            ext="${ext%"${ext##*[![:space:]]}"}"
            [[ -z "$ext" ]] && continue
            local key="${ext,,}"
            if [[ -n "${vscode_installed[$key]:-}" ]]; then
                echo "[i] VS Code extension already installed: $ext"
                continue
            fi
            echo "[+] Installing VS Code extension: $ext"
            code --install-extension "$ext" >/dev/null 2>&1 || {
                echo "[i] Failed to install extension: $ext (continuing)"
            }
        done < ./vscode/extensions.txt
    fi
}


ensure_fish_shell() {
    local FISH_BIN
    FISH_BIN="$(command -v fish)"
    if [[ -z "${FISH_BIN:-}" ]]; then
        echo "[!] fish not found"
        return 1
    fi
    if ! grep -qxF "$FISH_BIN" /etc/shells; then
        echo "[+] Adding fish to /etc/shells"
        echo "$FISH_BIN" | sudo tee -a /etc/shells >/dev/null
    fi
}

welcome() {
    echo "[+] Done! Welcome to mattlab!"

    if [[ "${CI:-}" == "true" || "${MATT_SKIP_WELCOME:-}" == "1" ]]; then
        echo "[i] CI mode: skipping chsh + exec fish"
        return 0
    fi

    ensure_fish_shell
    sudo chsh -s "$(command -v fish)" "$USER"

    if [[ -t 0 ]]; then
        exec fish
    else
        echo "[i] Shell changed to fish. Start a new session to use it."
    fi
}


main() {
    echo "[+] Bootstrap starting…"
    install_apt_packages
    install_eza
    install_delta
    install_docker
    install_obsidian
    install_vscode
    install_starship
    install_fastfetch
    install_powershell
    configure_fish
    install_cargo
    install_just
    configure_just_completions
    install_nerdfont
    install_uv
    configure_tmux
    configure_vscode
    configure_starship
    configure_powershell
    configure_fastfetch
    configure_git_delta
    configure_bashrc
    welcome
}

main "$@"
