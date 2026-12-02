#!/usr/bin/env zsh
# shellcheck disable=SC2296
# ShellCheck doesn't support zsh and reads this script as bash, so it reports zsh's parameter
# expansion flags, like ${(f)...} and ${(j:, :)...}, as errors. The directive above turns that check off.
set -e           # Exit immediately if a command fails
set -o pipefail  # Fail a pipeline if any command in it fails

# Colors for better output
RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
BLUE=$'\033[0;34m'
NC=$'\033[0m' # No Color

# Logging functions (errors are also collected and listed again in the summary at the end)
FAILURES=()
log_info()    { printf "%s\n" "${BLUE}ℹ️  $1${NC}"; }
log_success() { printf "%s\n" "${GREEN}✅ $1${NC}"; }
log_warning() { printf "%s\n" "${YELLOW}⚠️  $1${NC}"; }
log_error()   { printf "%s\n" "${RED}❌ $1${NC}"; FAILURES+=("$1"); }

# Check if running on macOS 26 or newer
if [[ "$(uname)" != "Darwin" ]]; then
    log_error "This script is designed for macOS only."
    exit 1
fi

MACOS_VERSION=$(sw_vers -productVersion | cut -d. -f1)
if [[ "$MACOS_VERSION" -lt 26 ]]; then
    log_error "This script requires macOS 26 or newer. You are running macOS $MACOS_VERSION."
    exit 1
fi

# Apple Silicon only. hw.optional.arm64 is 1 on Apple Silicon even when the terminal runs under
# Rosetta, where uname -m says x86_64; on Intel Macs it is 0 or missing.
if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != "1" ]]; then
    log_error "This script requires an Apple Silicon Mac. Intel Macs are not supported."
    exit 1
fi
# Under Rosetta, Homebrew and the other installers would set up Intel versions in the wrong places
if [[ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" == "1" ]]; then
    log_error "This terminal is running under Rosetta. Turn off 'Open using Rosetta' for it and run the script again."
    exit 1
fi
log_info "Starting macOS setup..."

# Setup type: given as --personal or --work (handy when running the script again), or asked for
SETUP_TYPE=""
case "${1:-}" in
    --personal) SETUP_TYPE=1 ;;
    --work)     SETUP_TYPE=2 ;;
    "")         ;;
    *)
        log_error "Unknown option: $1 (use --personal or --work)"
        exit 1
        ;;
esac

if [[ -z "$SETUP_TYPE" ]]; then
    echo ""
    printf "%s\n" "${BLUE}ℹ️  Is this a work or personal laptop?${NC}"
    echo "  1) Personal"
    echo "  2) Work"
    while [[ "$SETUP_TYPE" != [12] ]]; do
        read -r "SETUP_TYPE?Choose [1/2]: "
        if [[ "$SETUP_TYPE" != [12] ]]; then
            log_warning "Please enter 1 for Personal or 2 for Work."
        fi
    done
fi
echo ""

IS_WORK=false
if [[ "$SETUP_TYPE" == "2" ]]; then
    IS_WORK=true
    log_info "Setting up as a WORK laptop"
else
    log_info "Setting up as a PERSONAL laptop"
fi
echo ""

# Email for Git: defaults to the one Git already uses (when the script is run again), otherwise to the
# personal address on personal laptops; on a new work laptop one must be entered.
# git is only run when the Command Line Tools are installed: before that, /usr/bin/git opens their install dialog.
CURRENT_GIT_EMAIL=""
if xcode-select -p &>/dev/null; then
    CURRENT_GIT_EMAIL="$(git config --global user.email || true)"
fi
if [[ -n "$CURRENT_GIT_EMAIL" ]]; then
    DEFAULT_EMAIL="$CURRENT_GIT_EMAIL"
elif [[ "$IS_WORK" == true ]]; then
    DEFAULT_EMAIL=""
else
    DEFAULT_EMAIL="joakim@tveter.net"
fi
if [[ -n "$DEFAULT_EMAIL" ]]; then
    EMAIL_PROMPT="Please enter your email address for Git (default: $DEFAULT_EMAIL):"
else
    EMAIL_PROMPT="Please enter your work email address for Git:"
fi

USER_EMAIL=""
while [[ "$USER_EMAIL" != *@* ]]; do
    printf "%s\n" "${BLUE}ℹ️  $EMAIL_PROMPT${NC}"
    read -r USER_EMAIL
    if [[ -z "$USER_EMAIL" ]]; then
        USER_EMAIL="$DEFAULT_EMAIL"
    fi
    if [[ "$USER_EMAIL" != *@* ]]; then
        log_warning "That doesn't look like an email address — please try again."
    fi
done
log_success "Email set to: $USER_EMAIL"
echo ""

# Ask for the administrator password once and keep sudo alive until the script exits,
# so Homebrew and cask installers don't stop mid-run to prompt for it
log_info "Some installers need administrator rights — enter your password to continue."
if ! sudo -v; then
    log_error "Administrator rights are required to run this script."
    exit 1
fi
while true; do
    sudo -n true || exit
    sleep 50
    kill -0 "$$" || exit  # stop when the script is no longer running
done 2>/dev/null &
SUDO_KEEPALIVE_PID=$!

# When the script exits, stop the sudo keep-alive. If a command failed and set -e stopped the script
# before the summary at the end, say so, since that summary of problems isn't printed then.
on_exit() {
    local exit_code=$?
    kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    if (( exit_code != 0 )) && [[ "$REACHED_SUMMARY" != true ]]; then
        printf "%s\n" "${RED}❌ Setup stopped early because of the error above — fix it and run the script again; steps that already succeeded are skipped.${NC}"
    fi
}
trap on_exit EXIT

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

safe_source() {
    if [[ -f "$1" ]]; then
        set +e
        # shellcheck source=/dev/null
        source "$1"
        set -e
    fi
}

# Prints the brew binary's path (/opt/homebrew on Apple Silicon), or nothing if it isn't installed.
# Checks the install location rather than PATH: after a fresh install, brew is only on PATH in new login shells,
# so a re-run from the same terminal would otherwise run the Homebrew installer again.
# An Intel Homebrew in /usr/local (installed under Rosetta) is ignored, so the native one gets installed.
find_brew() {
    if [[ -x /opt/homebrew/bin/brew ]]; then
        print -r -- /opt/homebrew/bin/brew
    fi
    return 0
}

# Install Homebrew
BREW_FRESH_INSTALL=false
BREW_BIN="$(find_brew)"
if [[ -n "$BREW_BIN" ]]; then
    log_success "Homebrew is already installed at: $BREW_BIN"
else
    log_info "Installing Homebrew..."
    if ! BREW_INSTALLER="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; then
        log_error "Failed to download the Homebrew installer"
        exit 1
    fi
    /bin/bash -c "$BREW_INSTALLER"
    BREW_FRESH_INSTALL=true
    BREW_BIN="$(find_brew)"
    if [[ -z "$BREW_BIN" ]]; then
        log_error "Could not find the brew executable after installing Homebrew"
        exit 1
    fi
    log_success "Homebrew installation complete."
fi

# Add Homebrew to PATH in ~/.zprofile (the Oh My Zsh installer replaces ~/.zshrc, but leaves ~/.zprofile alone)
BREW_SHELLENV="eval \"\$($BREW_BIN shellenv)\""
if ! grep -qF "$BREW_SHELLENV" ~/.zprofile 2>/dev/null; then
    echo "$BREW_SHELLENV" >> ~/.zprofile
    log_success "Added Homebrew to PATH in ~/.zprofile"
fi

# Make brew available for the current session
eval "$("$BREW_BIN" shellenv)"
log_success "Homebrew is now available"

# Install Oh My Zsh
if [[ -d "${ZSH:-$HOME/.oh-my-zsh}" ]]; then
    log_success "Oh My Zsh is already installed."
else
    log_info "Installing Oh My Zsh..."
    # The installer backs up an existing ~/.zshrc to ~/.zshrc.pre-oh-my-zsh
    RUNZSH=no  # prevents the installer from launching a new zsh session
    CHSH=no    # prevents it from changing the default shell
    export RUNZSH CHSH
    if ! OMZ_INSTALLER="$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"; then
        log_error "Failed to download the Oh My Zsh installer"
        exit 1
    fi
    sh -c "$OMZ_INSTALLER"
    sed -i '' 's/ZSH_THEME="robbyrussell"/ZSH_THEME="agnoster"/' ~/.zshrc
    log_success "Oh My Zsh installation complete."
fi

# Install zsh plugins in the OMZ custom dir, or update them if they're already there
# (Oh My Zsh's own updates don't cover custom plugins)
ZSH_CUSTOM_DIR="${ZSH_CUSTOM:-${ZSH:-$HOME/.oh-my-zsh}/custom}"
for plugin in zsh-syntax-highlighting zsh-autosuggestions zsh-completions; do
    plugin_dir="$ZSH_CUSTOM_DIR/plugins/$plugin"
    if [[ -d "$plugin_dir/.git" ]]; then
        if git -C "$plugin_dir" pull --ff-only --quiet; then
            log_success "zsh plugin up to date: $plugin"
        else
            log_error "Failed to update zsh plugin: $plugin"
        fi
    elif [[ -d "$plugin_dir" ]]; then
        log_success "zsh plugin already installed (not a Git clone, so it isn't updated): $plugin"
    else
        log_info "Installing zsh plugin: $plugin..."
        if git clone --depth 1 "https://github.com/zsh-users/$plugin" "$plugin_dir"; then
            log_success "Installed zsh plugin: $plugin"
        else
            log_error "Failed to install zsh plugin: $plugin"
        fi
    fi
done

# Update plugins=() line in .zshrc (also migrates the old, incorrect plugin list).
# zsh-syntax-highlighting must be last; zsh-completions is loaded via fpath instead (see below).
OLD_PLUGINS_PATTERN='^plugins=\(git( zsh-syntax-highlighting zsh-autosuggestions zsh-completions)?\)$'
# Any single-line plugins=() that includes zsh-autosuggestions and ends with zsh-syntax-highlighting
CONFIGURED_PLUGINS_PATTERN='^plugins=\((.* )?zsh-autosuggestions( .*)? zsh-syntax-highlighting\)$'
if grep -qE "$CONFIGURED_PLUGINS_PATTERN" ~/.zshrc; then
    log_success "OMZ plugins already configured in ~/.zshrc"
elif grep -qE "$OLD_PLUGINS_PATTERN" ~/.zshrc; then
    sed -i '' -E "s/$OLD_PLUGINS_PATTERN/plugins=(git zsh-autosuggestions zsh-syntax-highlighting)/" ~/.zshrc
    log_success "Configured OMZ plugins in ~/.zshrc"
else
    log_warning "Could not configure OMZ plugins automatically — update the plugins=() line in ~/.zshrc so it"
    log_warning "includes zsh-autosuggestions and ends with zsh-syntax-highlighting, e.g.:"
    log_warning "  plugins=(git zsh-autosuggestions zsh-syntax-highlighting)"
fi

# zsh-completions must be added to fpath before Oh My Zsh is sourced, not loaded as a plugin
ZSH_COMPLETIONS_FPATH='fpath+=${ZSH_CUSTOM:-${ZSH:-~/.oh-my-zsh}/custom}/plugins/zsh-completions/src'
if grep -qF "$ZSH_COMPLETIONS_FPATH" ~/.zshrc; then
    log_success "zsh-completions already added to fpath in ~/.zshrc"
else
    sed -i '' "/^source .*oh-my-zsh\.sh/i\\
$ZSH_COMPLETIONS_FPATH
" ~/.zshrc
    if grep -qF "$ZSH_COMPLETIONS_FPATH" ~/.zshrc; then
        log_success "Added zsh-completions to fpath in ~/.zshrc"
    else
        log_warning "Could not find the Oh My Zsh source line in ~/.zshrc — add this before it manually:"
        log_warning "  $ZSH_COMPLETIONS_FPATH"
    fi
fi

# Install NVM + Node.js
NVM_VERSION="0.41.0"  # pinned for reproducibility; running the script again updates older installs to it

# Prints the installed NVM version, e.g. "0.40.8", or nothing if NVM isn't installed.
# Loads nvm.sh in a subshell with --no-use, so it doesn't switch Node.js versions.
installed_nvm_version() {
    [[ -s "$HOME/.nvm/nvm.sh" ]] || return 0
    (
        set +e  # nvm.sh isn't safe to source with set -e
        export NVM_DIR="$HOME/.nvm"
        source "$NVM_DIR/nvm.sh" --no-use >/dev/null 2>&1
        nvm --version 2>/dev/null
    ) || true
}

autoload -Uz is-at-least
current_nvm="$(installed_nvm_version)"
if [[ -n "$current_nvm" ]] && is-at-least "$NVM_VERSION" "$current_nvm"; then
    log_success "NVM $current_nvm is already installed."
else
    if [[ -n "$current_nvm" ]]; then
        log_info "Updating NVM $current_nvm → $NVM_VERSION..."
    else
        log_info "Installing NVM $NVM_VERSION..."
    fi
    # PROFILE=/dev/null stops the installer from editing ~/.zshrc; the config is added below.
    # Run on an existing ~/.nvm, the installer updates it in place.
    if curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/v$NVM_VERSION/install.sh" | PROFILE=/dev/null bash; then
        if [[ -n "$current_nvm" ]]; then
            log_success "Updated NVM $current_nvm → $NVM_VERSION"
        else
            log_success "Installed NVM $NVM_VERSION"
        fi
    elif [[ -n "$current_nvm" ]]; then
        log_error "Failed to update NVM to $NVM_VERSION — keeping NVM $current_nvm"
    else
        log_error "Failed to install NVM"
        exit 1
    fi
fi

# Ensure NVM is loaded in shell config
NVM_LOADER='# NVM Configuration
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"'

NVM_AUTO_USE='# Auto nvm use
autoload -U add-zsh-hook
load-nvmrc() {
  local nvmrc_path
  nvmrc_path="$(nvm_find_nvmrc)"
  if [ -n "$nvmrc_path" ]; then
    local nvmrc_node_version
    nvmrc_node_version=$(nvm version "$(cat "${nvmrc_path}")")
    if [ "$nvmrc_node_version" = "N/A" ]; then
      nvm install
    elif [ "$nvmrc_node_version" != "$(nvm version)" ]; then
      nvm use
    fi
  elif [ -n "$(PWD=$OLDPWD nvm_find_nvmrc)" ] && [ "$(nvm version)" != "$(nvm version default)" ]; then
    echo "Reverting to nvm default version"
    nvm use default
  fi
}
add-zsh-hook chpwd load-nvmrc
load-nvmrc'

if ! grep -q 'NVM_DIR' ~/.zshrc; then
    printf "\n%s\n" "$NVM_LOADER" >> ~/.zshrc
    log_success "Added NVM configuration to ~/.zshrc"
fi
if ! grep -q 'load-nvmrc' ~/.zshrc; then
    printf "\n%s\n" "$NVM_AUTO_USE" >> ~/.zshrc
    log_success "Added NVM auto-use functionality to ~/.zshrc"
fi

# Load NVM for current session (nvm.sh isn't safe to source with set -e)
export NVM_DIR="$HOME/.nvm"
safe_source "$NVM_DIR/nvm.sh"

# Install the latest LTS version of Node.js, or update to it when a newer LTS is out.
# nvm isn't safe to run with set -e (it uses non-zero exit codes for normal checks).
if type nvm &>/dev/null; then
    set +e
    # Use the version nvm.sh activated above, not 'nvm version default': the remote lookup
    # points the lts/* alias at the newest LTS, so default reads N/A until that is installed
    current_node="$(nvm current)"              # a version, or "none"/"system"
    latest_lts="$(nvm version-remote --lts)"   # e.g. v26.14.0, or N/A if nodejs.org can't be reached
    set -e

    if [[ "$latest_lts" != v* ]]; then
        if [[ "$current_node" == v* ]]; then
            log_warning "Couldn't check for a newer Node.js LTS — keeping Node.js $current_node"
        else
            log_error "Couldn't look up the latest Node.js LTS — run 'nvm install --lts' manually after setup"
        fi
    elif [[ "$current_node" == "$latest_lts" ]]; then
        log_success "Node.js $current_node is up to date"
    elif [[ "$current_node" == v* ]] && is-at-least "${latest_lts#v}" "${current_node#v}"; then
        # The default was switched to a newer, non-LTS release (e.g. v25 while the LTS is v24): keep it
        log_success "Node.js $current_node is newer than the latest LTS ($latest_lts) — keeping it"
    else
        reinstall_args=()
        if [[ "$current_node" == v* ]]; then
            log_info "Updating Node.js $current_node → $latest_lts with NVM (global npm packages are carried over)..."
            reinstall_args=(--reinstall-packages-from="$current_node")
        else
            log_info "Installing Node.js $latest_lts with NVM..."
        fi
        set +e
        nvm install --lts --latest-npm "${reinstall_args[@]}" && nvm alias default 'lts/*' && nvm use default
        nvm_status=$?
        set -e
        if [[ $nvm_status -ne 0 ]]; then
            log_error "Failed to install Node.js $latest_lts with NVM — run 'nvm install --lts' manually after setup"
        elif [[ "$current_node" == v* ]]; then
            log_success "Updated Node.js $current_node → $(node -v) (npm $(npm -v)), set as default"
            log_warning "Node.js $current_node is still installed — remove it with 'nvm uninstall $current_node' if you no longer need it"
        else
            log_success "Installed Node.js $(node -v) and npm $(npm -v), set as default"
        fi
    fi
else
    log_error "NVM not found in current session — Node.js not installed. Restart your terminal and run: nvm install --lts"
fi

### --- Install Apps via Homebrew ---
log_info "Installing applications with Homebrew..."

# Homebrew 7 asks for confirmation before installing or upgrading by default, which would stop the script
export HOMEBREW_NO_ASK=1

# Update Homebrew first (a fresh install is already up to date)
if [[ "$BREW_FRESH_INSTALL" == false ]]; then
    brew update || log_warning "Failed to update Homebrew"
fi

# Common apps for both setups
cask_apps=(
    "colour-contrast-analyser"
    # "dbeaver-community"
    "docker-desktop"
    # "espanso"
    "font-meslo-lg-nerd-font"
    # "ghostty"
    "google-chrome"
    "iterm2"
    # "logi-options+"
    "notunes"
    "postman"
    "proton-pass"
    "qlmarkdown"
    "raycast"
    "rider"
    "spotify"
    "syntax-highlight"
    "thaw"
    # "vivaldi"
    "vorssaint"
    "webstorm"
)

if [[ "$IS_WORK" == true ]]; then
    # Work-specific apps
    cask_apps+=(
#       "displaylink"
#       "figma"
        "microsoft-outlook"
        "microsoft-powerpoint"
        "microsoft-teams"
        "microsoft-word"
        "onedrive"
    )
else
    # Personal-specific apps
    cask_apps+=(
        "protonvpn"
        "proton-drive"
        "proton-mail"
    )
fi

# Casks installed from a .pkg (like the Microsoft apps) don't name their app in brew's JSON,
# so their apps are listed here. Keep this in sync when adding a .pkg cask to cask_apps.
typeset -A pkg_cask_apps=(
    microsoft-outlook    "Microsoft Outlook.app"
    microsoft-powerpoint "Microsoft PowerPoint.app"
    microsoft-teams      "Microsoft Teams.app"
    microsoft-word       "Microsoft Word.app"
    onedrive             "OneDrive.app"
)

# Prints where a cask installs its apps, one path per line, e.g. "/Applications/Google Chrome.app"
# (nothing if brew info fails). Reads brew's JSON output, because its text output changes between
# Homebrew versions, with the jq that comes with macOS (Homebrew's jq is installed further down).
# .target is the installed path, which is also right for apps a cask renames.
cask_app_paths() {
    if [[ -n "${pkg_cask_apps[$1]:-}" ]]; then
        print -r -- "/Applications/${pkg_cask_apps[$1]}"
        return 0
    fi
    brew info --json=v2 --cask "$1" 2>/dev/null \
        | /usr/bin/jq -r '.casks[].artifacts[] | select(has("app")) | .target // ("/Applications/" + .app[0])' 2>/dev/null \
        || true
}

# Install each cask app
for app in "${cask_apps[@]}"; do
    if brew list --cask "$app" &>/dev/null; then
        log_success "$app is already installed"
        continue
    fi

    # An app installed outside Homebrew (by hand, or by IT on a work laptop) makes the install fail with
    # "It seems there is already an App at ...", so skip it instead of reporting a failure on every run.
    # .pkg casks would install over it instead, replacing IT's copy, so skip those too.
    existing_app=""
    for app_path in ${(f)"$(cask_app_paths "$app")"}; do
        if [[ -n "$app_path" && -e "$app_path" ]]; then
            existing_app="$app_path"
            break
        fi
    done
    if [[ -n "$existing_app" ]]; then
        log_warning "$app is already at $existing_app but wasn't installed with Homebrew — skipping"
        log_warning "  Delete the app and run the script again if you want Homebrew to install and update it"
        continue
    fi

    log_info "Installing $app..."
    if brew install --cask "$app"; then
        log_success "Successfully installed $app"
    else
        log_error "Failed to install $app"
    fi
done

# Uninstall deprecated Quick Look plugins (.qlgenerator isn't loaded on macOS 15+, and the casks are disabled)
deprecated_casks=(
    "qlstephen"
    "webpquicklook"
)

removed_ql_plugin=false
for app in "${deprecated_casks[@]}"; do
    if brew list --cask "$app" &>/dev/null; then
        log_info "Uninstalling deprecated $app..."
        if brew uninstall --cask "$app"; then
            removed_ql_plugin=true
            log_success "Uninstalled $app"
        else
            log_error "Failed to uninstall $app"
        fi
    fi
done

# Reset Quick Look so it stops referencing the removed plugins
if [[ "$removed_ql_plugin" == true ]]; then
    qlmanage -r &>/dev/null || true
    log_success "Reset Quick Look"
fi

# Optional: Install some useful CLI tools
log_info "Installing useful CLI tools..."
cli_tools=(
    "ffmpeg"
    "fzf"
    "git"
    "imagemagick"
    "jq"
    "mas"
    "mpv"
    "neovim"
    "python"
    "ripgrep"
    "tree"
    "wget"
#   "yt-dlp"
    "zoxide"
)

for tool in "${cli_tools[@]}"; do
    if brew list "$tool" &>/dev/null; then
        log_success "$tool is already installed"
    else
        log_info "Installing $tool..."
        if brew install "$tool"; then
            log_success "Successfully installed $tool"
        else
            log_error "Failed to install $tool"
        fi
    fi
done

### --- Install Apps via curl ---
log_info "Installing applications with curl..."

# The installers below add their bin directories to ~/.zshrc, which this script doesn't load,
# so add them here to detect existing installs and report versions at the end.
# PNPM_HOME is also set in ~/.zshrc; 'pnpm self-update' needs it to find the install.
export PNPM_HOME="${PNPM_HOME:-$HOME/Library/pnpm}"
export PATH="$HOME/.local/bin:$PNPM_HOME/bin:$PATH"

# Apps installed via their own curl-based installers (format: "command_name:install_command")
# Common apps for both setups
curl_apps=(
    "pnpm:curl -fsSL https://get.pnpm.io/install.sh | sh -"
)

if [[ "$IS_WORK" == true ]]; then
    # Work-specific apps
    curl_apps+=(
    )
else
    # Personal-specific apps
    curl_apps+=(
        "claude:curl -fsSL https://claude.ai/install.sh | bash"
    )
fi

# Commands that update an already installed app from the list above, since running its installer
# again doesn't. Apps not listed here (like Claude Code) update themselves.
typeset -A curl_app_updates=(
    pnpm "pnpm self-update"
)

for entry in "${curl_apps[@]}"; do
    app_name="${entry%%:*}"
    install_cmd="${entry#*:}"
    update_cmd="${curl_app_updates[$app_name]:-}"

    if command_exists "$app_name" && [[ -z "$update_cmd" ]]; then
        log_success "$app_name is already available"
    elif command_exists "$app_name"; then
        log_info "Checking $app_name for updates..."
        old_version="$("$app_name" --version 2>/dev/null || true)"
        if eval "$update_cmd"; then
            new_version="$("$app_name" --version 2>/dev/null || true)"
            if [[ "$old_version" != "$new_version" ]]; then
                log_success "Updated $app_name $old_version → $new_version"
            else
                log_success "$app_name $new_version is up to date"
            fi
        else
            log_error "Failed to update $app_name — keeping $app_name $old_version"
        fi
    else
        log_info "Installing $app_name..."
        if eval "$install_cmd"; then
            log_success "Successfully installed $app_name"
        else
            log_error "Failed to install $app_name"
        fi
    fi
done

# Install or update .NET SDKs via Microsoft's dotnet-install script (into ~/.dotnet, side by side).
# Running it for a channel installs that channel's latest patch, or does nothing if it's already there.
DOTNET_DIR="$HOME/.dotnet"
dotnet_channels=("8.0" "10.0" "11.0")

# Sorts SDK versions oldest to newest, printing one per line. Releases (10.0.104) sort by their numbers.
# Previews and RCs (11.0.100-rc.2.25502.107) sort by their build number (25502.107), not the preview/RC
# number, which starts again at 1 for RCs: rc.1 is newer than preview.7.
sort_versions() {
    (( $# )) || return 0
    printf '%s\n' "$@" | sort -t. -k1,1n -k2,2n -k3,3n -k5,5n -k6,6n
}

# Lists a channel's installed SDK versions, oldest to newest, one per line, e.g. "10.0.103" then "10.0.104".
# Previews and RCs (e.g. 11.0.100-rc.2.25502.107) are listed before the releases: a numeric sort
# alone puts them after 11.0.100, so they would be taken for the newest version.
installed_dotnet_sdks() {
    setopt local_options null_glob  # no SDKs installed → empty list instead of a "no matches found" error
    local dir version prereleases=() releases=()
    for dir in "$DOTNET_DIR/sdk/${1%.0}".*; do
        [[ -d "$dir" ]] || continue
        version="${dir##*/}"
        if [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            releases+=("$version")
        elif [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+- ]]; then
            prereleases+=("$version")
        fi
    done
    sort_versions "${prereleases[@]}"
    sort_versions "${releases[@]}"
}

# Prints the newest installed SDK version for a channel, e.g. "10.0.104" (empty if none)
latest_dotnet_sdk() {
    local sdks=($(installed_dotnet_sdks "$1"))
    print -r -- "${sdks[-1]}"
}

# Picks the reason out of what dotnet-install wrote to stderr: its last "Error:" line without the
# "dotnet_install: Error: " prefix, or else its last line (e.g. a curl error). Empty if it wrote nothing.
dotnet_install_error() {
    local line last_line="" last_error=""
    for line in "${(@f)1}"; do
        [[ -n "$line" ]] || continue
        last_line="$line"
        if [[ "$line" == *"Error: "* ]]; then
            last_error="${line#*Error: }"
        fi
    done
    print -r -- "${last_error:-$last_line}"
}

if DOTNET_INSTALLER="$(curl -fsSL https://dot.net/v1/dotnet-install.sh)"; then
    for channel in "${dotnet_channels[@]}"; do
        log_info "Checking .NET SDK $channel for updates..."
        before="$(latest_dotnet_sdk "$channel")"
        # stdout is silenced (progress chatter). stderr (errors) is captured, so the summary can say why
        # it failed, and then shown as usual. The word after the script becomes its $0, which it passes
        # to basename: it must be a name (not "--", which makes basename fail and the installer exit).
        installer_failed=false
        installer_errors="$(bash -c "$DOTNET_INSTALLER" dotnet-install.sh --channel "$channel" --install-dir "$DOTNET_DIR" --no-path 2>&1 >/dev/null)" \
            || installer_failed=true
        if [[ -n "$installer_errors" ]]; then
            print -r -- "$installer_errors" >&2
        fi
        if ! $installer_failed; then
            after="$(latest_dotnet_sdk "$channel")"
            if [[ -z "$before" ]]; then
                log_success "Installed .NET SDK $after"
            elif [[ "$before" != "$after" ]]; then
                log_success "Updated .NET SDK $channel: $before → $after"
            else
                log_success ".NET SDK $after is up to date"
            fi
        else
            reason="$(dotnet_install_error "$installer_errors")"
            log_error "Failed to install or update .NET SDK $channel${reason:+: $reason}"
        fi
    done

    # dotnet-install updates the dotnet launcher with a plain cp, which rewrites the file in place.
    # macOS caches a binary's code signature by file (inode), so once the old launcher has run, the
    # kernel kills every launch of the new contents (exit 137). Replacing it with a fresh copy via
    # mv gives it a new inode, which macOS checks from scratch. Done every run, so it also repairs
    # a launcher broken by an earlier update.
    if [[ -f "$DOTNET_DIR/dotnet" ]]; then
        if cp -p "$DOTNET_DIR/dotnet" "$DOTNET_DIR/dotnet.new" && mv -f "$DOTNET_DIR/dotnet.new" "$DOTNET_DIR/dotnet"; then
            log_success "Refreshed the dotnet launcher so macOS accepts its signature"
        else
            rm -f "$DOTNET_DIR/dotnet.new"
            log_error "Failed to refresh the dotnet launcher — if dotnet is killed at launch, reinstall it"
        fi
    fi
else
    log_error "Failed to download the .NET install script"
fi

# Warn about older SDKs left behind by updates (dotnet-install never removes them)
for channel in "${dotnet_channels[@]}"; do
    channel_sdks=($(installed_dotnet_sdks "$channel"))  # oldest to newest
    if (( ${#channel_sdks[@]} > 1 )); then
        log_warning ".NET $channel has ${#channel_sdks[@]} SDKs installed: ${(j:, :)channel_sdks}"
        log_warning "  The older ones can be deleted from ~/.dotnet/sdk to free up space (keep ${channel_sdks[-1]})"
    fi
done

DOTNET_CONFIG='# .NET Configuration
export DOTNET_ROOT="$HOME/.dotnet"
export PATH="$HOME/.dotnet:$HOME/.dotnet/tools:$PATH"'
if ! grep -q 'DOTNET_ROOT' ~/.zshrc; then
    printf "\n%s\n" "$DOTNET_CONFIG" >> ~/.zshrc
    log_success "Added .NET configuration to ~/.zshrc"
fi
export DOTNET_ROOT="$DOTNET_DIR"
export PATH="$DOTNET_DIR:$DOTNET_DIR/tools:$PATH"

# Set up zoxide (the 'z' command) in the shell. This is the last change to ~/.zshrc because
# zoxide wants to be initialized at the end of the file. The check stops new shells from
# printing an error if zoxide isn't installed, and returns 0 so agnoster doesn't show ✘.
ZOXIDE_CONFIG='# zoxide (keep this at the end of the file)
if command -v zoxide >/dev/null; then
  eval "$(zoxide init zsh)"
fi'
if ! grep -q 'zoxide init' ~/.zshrc; then
    printf "\n%s\n" "$ZOXIDE_CONFIG" >> ~/.zshrc
    log_success "Added zoxide to ~/.zshrc"
fi

# Install Mac App Store apps using mas
if command_exists mas; then
    log_info "Installing Mac App Store applications..."

    # Array of Mac App Store apps (format: "app_id:app_name")
    mas_apps=(
        "1596283165:rcmd"
    )

    for entry in "${mas_apps[@]}"; do
        app_id="${entry%%:*}"
        app_name="${entry##*:}"

        if mas list | awk -v id="$app_id" '$1 == id { found = 1 } END { exit !found }'; then
            log_success "$app_name is already installed"
        else
            log_info "Installing $app_name from Mac App Store..."
            # mas needs root to install apps (see 'mas help install'); sudo is kept alive above, so this doesn't prompt
            if sudo mas install "$app_id"; then
                log_success "Successfully installed $app_name"
            else
                log_error "Failed to install $app_name — make sure you are signed in to the App Store"
            fi
        fi
    done
else
    log_warning "mas not available — skipping Mac App Store installations"
fi

# Upgrade everything installed with Homebrew, including packages this script didn't install.
# Newer Homebrew versions also upgrade apps that update themselves (like Chrome);
# HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS leaves those to their own updaters.
log_info "Upgrading Homebrew packages..."
if HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS=1 brew upgrade; then
    log_success "Homebrew packages are up to date"
else
    log_error "Failed to upgrade some Homebrew packages — run 'brew upgrade' to see which"
fi

# Remove Homebrew's downloaded installers and old versions now that everything is installed
log_info "Cleaning up Homebrew downloads..."
if brew cleanup --prune=all; then
    log_success "Cleaned up Homebrew downloads"
else
    log_warning "Failed to clean up Homebrew downloads"
fi

# Create development directory structure
log_info "Creating development directory structure..."
CODE_DIR="$HOME/Code"
if [[ ! -d "$CODE_DIR" ]]; then
    mkdir -p "$CODE_DIR"
    log_success "Created development directory: ~/Code"
else
    log_success "Development directory already exists: ~/Code"
fi

# Configure Git
log_info "Configuring Git..."
if command_exists git; then
    git config --global user.name "Joakim Tveter"
    log_success "Set global Git name to: Joakim Tveter"

    git config --global user.email "$USER_EMAIL"
    log_success "Set global Git email to: $USER_EMAIL"

    git config --global init.defaultBranch main
    log_success "Set default branch for new repositories to: main"

    git config --global push.autoSetupRemote true
    log_success "Set first push of a new branch to set its upstream automatically"

    # Ignore Finder's .DS_Store files in every repository. Git reads ~/.config/git/ignore
    # automatically, unless core.excludesFile points to another file.
    GIT_IGNORE_FILE="$(git config --global --type=path --get core.excludesFile || true)"
    GIT_IGNORE_FILE="${GIT_IGNORE_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore}"
    if grep -qxF '.DS_Store' "$GIT_IGNORE_FILE" 2>/dev/null; then
        log_success ".DS_Store is already ignored in all Git repositories"
    else
        mkdir -p "${GIT_IGNORE_FILE:h}"
        # Start on a new line if the file doesn't end with one
        if [[ -s "$GIT_IGNORE_FILE" && -n "$(tail -c1 "$GIT_IGNORE_FILE")" ]]; then
            echo >> "$GIT_IGNORE_FILE"
        fi
        echo '.DS_Store' >> "$GIT_IGNORE_FILE"
        log_success "Set Git to ignore .DS_Store in all repositories"
    fi

    log_info "Git configuration complete:"
    log_info "  👤 Global name: Joakim Tveter"
    log_info "  📧 Email: $USER_EMAIL"
else
    log_warning "Git not found - skipping Git configuration"
fi

# Configure macOS Settings
log_info "Configuring macOS settings..."

# Quit System Settings so it doesn't overwrite the changes below
osascript -e 'quit app "System Settings"' 2>/dev/null || true

# Dock: Auto-hide
defaults write com.apple.dock autohide -bool true
defaults write com.apple.dock autohide-delay -float 0
defaults write com.apple.dock autohide-time-modifier -int 0
log_success "Dock: Auto-hide enabled, no delay or animation"
defaults write com.apple.dock tilesize -int 32
log_success "Dock: Resize the dock"
defaults write com.apple.dock show-recents -bool false
log_success "Dock: Remove recent applications"
defaults write com.apple.dock minimize-to-application -bool true
log_success "Dock: Minimize windows into application icon"
defaults write com.apple.dock mineffect -string "scale"
log_success "Dock: Set minimize animation to scale effect"

defaults write -g AppleShowAllExtensions -bool true
log_success "Finder: Show file extensions"
defaults write com.apple.finder ShowStatusBar -bool true
defaults write com.apple.finder ShowPathbar -bool true
log_success "Finder: Show path bar and status bar"
defaults write com.apple.finder ShowRecentTags -bool false
log_success "Finder: Removed tags from sidebar"
defaults write com.apple.finder ShowExternalHardDrivesOnDesktop -bool false
defaults write com.apple.finder ShowRemovableMediaOnDesktop -bool false
log_success "Finder: Hide external hard drives and CDs from desktop"
defaults write com.apple.finder NewWindowTarget -string "PfHm"
defaults write com.apple.finder NewWindowTargetPath -string "file://${HOME}/"
log_success "Finder: New windows open home folder"
defaults write com.apple.finder _FXSortFoldersFirst -bool true
defaults write com.apple.finder _FXSortFoldersFirstOnDesktop -bool true
log_success "Finder: Keep folders on top in windows and desktop"
# Sidebar items (Recents, hard disks, Shared, Trash) are stored in sharedfilelist .sfl files
# on modern macOS, not in defaults, so they have to be set manually
log_warning "Finder: Hide Recents, hard disks, Shared and Trash manually in Finder > Settings > Sidebar"

# Trackpad: Secondary click with bottom-right corner
defaults write com.apple.AppleMultitouchTrackpad TrackpadCornerSecondaryClick -int 2
defaults write com.apple.AppleMultitouchTrackpad TrackpadRightClick -bool false
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadCornerSecondaryClick -int 2
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadRightClick -bool false
defaults -currentHost write NSGlobalDomain com.apple.trackpad.trackpadCornerClickBehavior -int 1
defaults -currentHost write NSGlobalDomain com.apple.trackpad.enableSecondaryClick -bool true
log_success "Trackpad: Secondary click set to bottom-right corner"

# Trackpad: App Exposé with three-finger swipe down
defaults write com.apple.dock showAppExposeGestureEnabled -bool true
defaults write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerVertSwipeGesture -int 2
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerVertSwipeGesture -int 2
log_success "Trackpad: App Exposé enabled (swipe down with 3 fingers)"

# Restart Dock and Finder to apply changes (killall fails if the process isn't running)
killall Dock 2>/dev/null || true
killall Finder 2>/dev/null || true

log_success "macOS settings configured"

# Display versions of installed tools
echo ""
log_info "Installed versions:"
command_exists brew && echo "  Homebrew: $(brew --version | head -n1)"
command_exists node && echo "  Node.js: $(node -v)"
command_exists npm && echo "  npm: $(npm -v)"
command_exists git && echo "  Git: $(git --version)"
command_exists dotnet && echo "  .NET SDKs: $(dotnet --list-sdks | awk '{print $1}' | paste -sd ',' - | sed 's/,/, /g')"
command_exists claude && echo "  Claude Code: $(claude --version)"

# Summary: repeat any errors here so they aren't lost in the scrollback
REACHED_SUMMARY=true  # tells on_exit the script ran to the end
echo ""
if (( ${#FAILURES[@]} > 0 )); then
    printf "%s\n" "${RED}❌ Setup finished with ${#FAILURES[@]} problem(s):${NC}"
    for failure in "${FAILURES[@]}"; do
        printf "%s\n" "${RED}   • $failure${NC}"
    done
    log_info "Fix these and run the script again — steps that already succeeded are skipped."
else
    log_success "Setup complete! Your Mac is ready to go 🚀"
fi
log_info "Restart your terminal or run 'exec zsh -l' to ensure all changes take effect."
log_warning "Some macOS settings (e.g. trackpad) require a logout or restart to take effect."
log_warning "Quick Look: launch QLMarkdown and Syntax Highlight once each to complete their setup."
log_warning "iTerm2: select 'MesloLGS Nerd Font' in Settings > Profiles > Text > Font so the agnoster prompt displays correctly."

# Exit with 1 if anything failed, so callers can tell the run wasn't clean
if (( ${#FAILURES[@]} > 0 )); then
    exit 1
fi
exit 0
