#!/usr/bin/env bash
set -euo pipefail

if [[ $EUID -eq 0 ]]; then
    echo "[!] Do NOT run this script with sudo."
    echo "    Just execute ./setup.sh as your normal user; it will prompt for your sudo password when needed."
    exit 1
fi

TMPDIR="$(mktemp -d)"
cleanup() { rm -rf "$TMPDIR"; }
trap cleanup EXIT

install_apt_packages() {
    echo "[+] Installing apt packages"
    sudo apt-get update -qq
    sudo apt-get install -y --no-install-recommends \
        ca-certificates curl wget gnupg git \
        cmake gcc pkg-config fish fontconfig libfontconfig1-dev \
        unzip p7zip-full tmux plocate libnotify4 libsecret-1-0 \
        fzf zoxide eza bat fd-find ripgrep git-delta btop >/dev/null
}

install_cargo() {
    export PATH="$HOME/.cargo/bin:$PATH"
    if command -v cargo >/dev/null 2>&1; then
        echo "[+] cargo already installed – skipping"
        return 0
    fi
    echo "[+] Installing Rust toolchain via rustup"
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --profile minimal --no-modify-path >/dev/null
}

install_just() {
    if [[ -x "$HOME/.cargo/bin/just" ]]; then
        echo "[+] just already installed – skipping"
        return 0
    fi
    echo "[+] Installing just via cargo"
    cargo install --locked just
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

    sudo dpkg -i "$DEB" >/dev/null || sudo apt-get -f install -y >/dev/null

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
    sudo sh "$INSTALLER" >/dev/null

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

    sudo dpkg -i "$DEB" >/dev/null || sudo apt-get -f install -y >/dev/null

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
    sudo dpkg -i "$DEB" >/dev/null || sudo apt-get -f install -y >/dev/null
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
    sudo dpkg -i "$MS_PKG" >/dev/null || sudo apt-get -f install -y >/dev/null
    sudo apt-get update -qq
    sudo apt-get install -y powershell >/dev/null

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
