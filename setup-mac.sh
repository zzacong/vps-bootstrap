#!/bin/zsh
# ============================================================
# setup-mac.sh  (new Mac bootstrap: packages, shell, dotfiles)
#
# Assumes the manual prerequisites from the README are done:
#   1. Xcode Command Line Tools  (xcode-select --install)
#   2. Homebrew                  (the official installer)
#   3. 1Password installed, signed in, with
#      Settings -> Developer -> SSH agent enabled, holding a key
#      whose public half is on the GitHub account that owns the
#      dotfiles.
# The script asserts all three up front and prints the exact
# command to run when one is missing.
#
# Run on a fresh MacBook, as the user you'll use day-to-day:
#   zsh -c "$(curl -fsSL https://raw.githubusercontent.com/zzacong/vps-bootstrap/main/setup-mac.sh)"
#
# Installs fish, the zsh login shell (oh-my-zsh + two plugins),
# brew formulae and casks, Node via fnm, Rust via rustup, uv
# tools, and then yadm-clones the dotfiles.
#
# This script is zsh, not bash: macOS ships a recent zsh (5.x)
# but its /bin/bash is frozen at 3.2 (2007) until Homebrew
# installs a modern one. So zsh is the only guaranteed-modern
# interpreter on a fresh Mac. Same principle as the VPS flow,
# which uses bash because Ubuntu's bash is modern.
# ============================================================

# Fail fast on any error, unset variable, or pipe failure.
set -euo pipefail

# The dotfiles repo is cloned with yadm near the end. It is an
# SSH URL, authenticated by the 1Password SSH agent checked in
# the preflight; no key is generated on this Mac.
DOTFILES_REPO="git@github.com:zzacong/dotfiles.git"

# This script is macOS-only.
if [ "$(uname -s)" != "Darwin" ]; then
  echo "setup-mac.sh is for macOS only." >&2
  exit 1
fi

# Don't run as root: everything installs into your home dir, and
# Homebrew explicitly refuses to run as root.
if [ "$(id -u)" -eq 0 ]; then
  echo "Do NOT run this as root. Run it as your normal user." >&2
  exit 1
fi

# ------------------------------------------------------------
# Cleanup + helper plumbing
# ------------------------------------------------------------
require_command() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Required command not found: $1" >&2
    exit 1
  }
}
require_command curl

# One EXIT trap drives everything: removes the temp files the
# script writes. zsh's set -u is happy expanding an empty array,
# so no :- guard (bash would need it).
CLEANUP_FILES=()
cleanup() {
  local f
  for f in "${CLEANUP_FILES[@]}"; do
    rm -f "$f"
  done
}
trap cleanup EXIT

# ------------------------------------------------------------
# 0. Preflight: the manual prerequisites
# ------------------------------------------------------------
# Everything below assumes these three are done. Check them here
# so the script fails in the first second, not after installing
# twenty formulas.
#
# Command Line Tools provide git and the compiler toolchain.
if ! xcode-select -p >/dev/null 2>&1 || [ ! -d "$(xcode-select -p)" ]; then
  echo "Xcode Command Line Tools are not installed." >&2
  echo "    Run: xcode-select --install" >&2
  echo "    Click Install in the dialog, wait for it to finish, then re-run this script." >&2
  exit 1
fi
require_command git

# Homebrew: /opt/homebrew on Apple Silicon, /usr/local on Intel.
if [ -x /opt/homebrew/bin/brew ]; then
  HOMEBREW_PREFIX=/opt/homebrew
elif [ -x /usr/local/bin/brew ]; then
  HOMEBREW_PREFIX=/usr/local
else
  echo "Homebrew is not installed." >&2
  echo "    Run:" >&2
  echo '      /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"' >&2
  echo "    then re-run this script." >&2
  exit 1
fi
# Put brew on PATH for the rest of this script's shell.
eval "$("$HOMEBREW_PREFIX/bin/brew" shellenv)"

# 1Password's agent socket lives in its group container, which only
# exists once the app has run. A licensed, signed-in app is not
# something a bootstrap can install, so check for the container and
# fail with the checklist rather than at the clone with a bare
# publickey error.
OP_AGENT_SOCK="$HOME/.config/1password/agent.sock"
OP_AGENT_TARGET="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
if [ ! -d "$(dirname "$OP_AGENT_TARGET")" ]; then
  echo "1Password is not set up on this Mac." >&2
  echo "    Install and sign in to 1Password, then enable" >&2
  echo "    Settings -> Developer -> SSH agent, holding a key whose public half" >&2
  echo "    is on the GitHub account owning $DOTFILES_REPO. Re-run when done." >&2
  exit 1
fi

# ------------------------------------------------------------
# 1. zsh login shell: oh-my-zsh + plugins
# ------------------------------------------------------------
# fish is the shell you actually type into; it comes from the brew
# formulae in step 2, and the dotfiles' fish config is what starts
# it. This section sets up the login shell instead. macOS keeps zsh
# as that, and it still earns its keep: SSH into the Mac and
# `zsh -c` both land in zsh, and the dotfiles' .zshrc is what makes
# that usable.
#
# --unattended skips the interactive prompts and does NOT change
# the default shell (zsh is already the default on macOS). The
# installer hard-exits 1 if the target directory
# already exists, so guard it to stay re-runnable.
#
# Mirror the installer's own resolution so the guard and the
# install agree: with ZDOTDIR set (and not $HOME) oh-my-zsh goes
# to $ZDOTDIR/ohmyzsh, otherwise $ZSH or $HOME/.oh-my-zsh. This
# matters because --unattended sets OVERWRITE_CONFIRMATION=no, so
# a guard that misses re-runs the installer and replaces the
# dotfiles' .zshrc with the stock template without asking.
echo "### Installing oh-my-zsh ###"
if [ -n "${ZDOTDIR:-}" ] && [ "$ZDOTDIR" != "$HOME" ]; then
  ZSH_DIR="${ZSH:-$ZDOTDIR/ohmyzsh}"
else
  ZSH_DIR="${ZSH:-$HOME/.oh-my-zsh}"
fi
if [ ! -d "$ZSH_DIR" ]; then
  sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
else
  echo "    Already installed, skipping."
fi

# The plugins that don't ship with oh-my-zsh are cloned into its
# custom directory; oh-my-zsh loads any plugin there that the
# .zshrc lists by name. --depth=1 keeps each clone shallow and
# fast. Each clone is skipped if it already exists so the script
# is re-runnable.
ZSH_CUSTOM_DIR="${ZSH_CUSTOM:-$ZSH_DIR/custom}"

echo "### Installing zsh-autosuggestions plugin ###"
if [ ! -d "$ZSH_CUSTOM_DIR/plugins/zsh-autosuggestions" ]; then
  git clone --depth=1 https://github.com/zsh-users/zsh-autosuggestions "$ZSH_CUSTOM_DIR/plugins/zsh-autosuggestions"
else
  echo "    Already cloned, skipping."
fi

echo "### Installing fast-syntax-highlighting plugin ###"
if [ ! -d "$ZSH_CUSTOM_DIR/plugins/fast-syntax-highlighting" ]; then
  git clone --depth=1 https://github.com/zdharma-continuum/fast-syntax-highlighting "$ZSH_CUSTOM_DIR/plugins/fast-syntax-highlighting"
else
  echo "    Already cloned, skipping."
fi

# ------------------------------------------------------------
# 2. Brew formulae and casks
# ------------------------------------------------------------
# The core set mirrors the VPS flow (editor, pager tools, yazi,
# yadm for dotfiles) plus the extra tools this machine actually
# uses day-to-day. git is here to upgrade a tool macOS already
# has: the CLT's build lags Homebrew's by several minor versions,
# and brew's PATH wins from here on. macOS ships the real
# `fd`/`bat` names, so no symlink dance like Ubuntu's fdfind/batcat.
FORMULAS=(
  neovim
  bat
  ripgrep
  fd
  yazi
  yadm
  git
  gh
  git-delta
  jq
  uv
  bun
  btop
  fastfetch
  ffmpeg
  oha
  pnpm
  fnm
  fish
  starship
  zoxide
  direnv
  zig
  go
  just
  just-lsp
  imagemagick
  resvg
)
echo "### Installing brew formulas: ${FORMULAS[*]} ###"
brew install "${FORMULAS[@]}"

# Verify the installed binaries actually landed (Homebrew can
# rename or drop formulas in future releases). git-delta ships
# the `delta` binary, imagemagick ships `magick`, and yazi ships
# both the file manager and `ya`, its plugin CLI.
echo "### Verifying installed commands ###"
MISSING=""
for cmd in nvim bat rg fd yazi ya yadm git gh delta jq uv bun btop fastfetch ffmpeg oha pnpm fnm fish starship zoxide direnv zig go just just-lsp magick resvg; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "    Missing command: $cmd" >&2
    MISSING="$MISSING $cmd"
  fi
done
if [ -n "$MISSING" ]; then
  echo "    Missing:$MISSING -- fix the brew install, then re-run." >&2
  exit 1
fi

# The two Nerd Fonts cover the terminal and nvim statusline;
# keycastr is the keystroke overlay. Fonts install per-user and
# keycastr is an app, so neither asks for a password. blackhole-2ch
# installs a system pkg and installs near the end instead, so a
# declined password does not abort the steps that matter.
# 1password-cli is a cask that ships a command (`op`); it lands
# before section 8, which wires up the 1Password SSH agent.
CASKS=(
  font-caskaydia-cove-nerd-font
  font-geist-mono-nerd-font
  keycastr
  1password-cli
)
echo "### Installing brew casks: ${CASKS[*]} ###"
brew install --cask "${CASKS[@]}"

# Casks install apps, fonts, and drivers rather than commands, so
# verify against brew's own record instead of `command -v`.
echo "### Verifying installed casks ###"
MISSING=""
for cask in "${CASKS[@]}"; do
  if ! brew list --cask "$cask" >/dev/null 2>&1; then
    echo "    Missing cask: $cask" >&2
    MISSING="$MISSING $cask"
  fi
done
if [ -n "$MISSING" ]; then
  echo "    Missing:$MISSING -- fix the brew install, then re-run." >&2
  exit 1
fi

# ------------------------------------------------------------
# 3. Neovim: vim-plug + undodir
# ------------------------------------------------------------
# vim-plug: the standard plugin manager for (n)vim.
echo "### Installing vim-plug for neovim ###"
curl -fLo "${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site/autoload/plug.vim" --create-dirs \
  https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim

# init.vim sets `undodir` here; make sure it exists or nvim
# errors on every undo write.
mkdir -p "$HOME/.local/share/nvim/undodir"

# ------------------------------------------------------------
# 4. Node via fnm (node version manager, via Homebrew)
# ------------------------------------------------------------
# ~/.zshrc lists the `fnm` plugin and pnpm, so node is needed.
# fnm comes from brew here (no curl installer + symlink dance
# like the VPS, where apt has no fnm). pnpm is installed via
# brew too -- not corepack, which newer Node LTS no longer ships.
echo "### Installing latest LTS Node via fnm ###"
eval "$(fnm env)"
fnm install --lts
fnm default lts-latest

# Put fnm's node on PATH for this shell and confirm node actually
# works. pnpm is validated by the brew formula check above.
eval "$(fnm env)"
node --version

# ------------------------------------------------------------
# 5. Rust via rustup
# ------------------------------------------------------------
# The official installer from https://rust-lang.org/tools/install/.
# -y answers the confirmation prompt. --no-modify-path leaves shell
# files alone (rustup would otherwise edit ~/.zshenv), keeping the
# dotfiles the only owner of shell config; the dotfiles must source
# `$HOME/.cargo/env` so cargo is on PATH in future shells.
if [ -x "$HOME/.cargo/bin/rustup" ]; then
  echo "### Rust already installed, skipping ###"
else
  echo "### Installing Rust via rustup ###"
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path
fi
# Put cargo on PATH for this shell so the check below works.
if [ -f "$HOME/.cargo/env" ]; then
  . "$HOME/.cargo/env"
fi
MISSING=""
for cmd in cargo rustc; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "    Missing command: $cmd -- check the rustup install." >&2
    MISSING="$MISSING $cmd"
  fi
done
if [ -n "$MISSING" ]; then
  echo "    Missing:$MISSING -- fix the rust install, then re-run." >&2
  exit 1
fi

# ------------------------------------------------------------
# 6. uv tools (Python CLIs, each in its own venv)
# ------------------------------------------------------------
# uv (from brew above) installs each tool into its own venv and
# links the binary into ~/.local/bin. Guarded so a re-run doesn't
# hit the network: uv errors if the tool is already installed.
echo "### Installing uv tools ###"
if ! uv tool list 2>/dev/null | grep -q '^yt-dlp'; then
  uv tool install yt-dlp
fi
# ~/.local/bin is added to PATH only by the dotfiles' .zshrc in an
# interactive shell, so this script's non-interactive shell can't
# `command -v` the tool. Verify the linked binary directly instead.
if [ ! -x "$HOME/.local/bin/yt-dlp" ]; then
  echo "    Missing uv tool: yt-dlp" >&2
  exit 1
fi

# ------------------------------------------------------------
# 7. 1Password SSH agent (the GitHub credential)
# ------------------------------------------------------------
# Like the VPS flow, this Mac keeps no GitHub key of its own: the
# operator's 1Password key signs the dotfiles clone.
# 1Password's agent listens on a socket inside the app's group
# container; ~/.config/1password/agent.sock is a stable short path to
# it, and ~/.ssh/config points IdentityAgent at that path. A
# fresh Mac has neither, so create both before the clone. The
# container itself was asserted in the preflight.
mkdir -p "$(dirname "$OP_AGENT_SOCK")"
if [ -L "$OP_AGENT_SOCK" ]; then
  # Re-point a stale link. A real file there is left alone: better
  # to warn than to clobber something put there on purpose.
  if [ "$(readlink "$OP_AGENT_SOCK")" != "$OP_AGENT_TARGET" ]; then
    echo "### Re-pointing $OP_AGENT_SOCK ###"
    ln -sfn "$OP_AGENT_TARGET" "$OP_AGENT_SOCK"
  fi
elif [ -e "$OP_AGENT_SOCK" ]; then
  echo "    $OP_AGENT_SOCK exists and is not a symlink; leaving it alone."
else
  echo "### Linking $OP_AGENT_SOCK to 1Password's agent socket ###"
  ln -s "$OP_AGENT_TARGET" "$OP_AGENT_SOCK"
fi

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
# macOS points SSH_AUTH_SOCK at its own agent, not 1Password's, so
# the config line is what routes ssh (and the git clone) to the
# 1Password key. The dotfiles don't track this file and the clone
# is what needs it, so pre-seed it. Enabling 1Password's SSH agent
# can write its own long IdentityAgent path into this file; that
# line is rewritten to the short socket link above. Any other
# existing file is only warned about, since it may carry hosts and
# options worth keeping.
SSH_CONFIG="$HOME/.ssh/config"
# Matches the long container path (what 1Password writes) and the old
# ~/.1password short path (what earlier runs of this script wrote).
OP_STALE_AGENT_RE='(Group Containers/2BUA8C4S2C\.com\.1password/t/agent\.sock|~/\.1password/agent\.sock)'
if [ ! -f "$SSH_CONFIG" ]; then
  echo "### Writing ~/.ssh/config (1Password SSH agent) ###"
  cat > "$SSH_CONFIG" <<'EOF'
Host *
  IdentityAgent ~/.config/1password/agent.sock
EOF
  chmod 600 "$SSH_CONFIG"
elif grep -qE "^[[:space:]]*IdentityAgent[[:space:]].*$OP_STALE_AGENT_RE" "$SSH_CONFIG"; then
  echo "### Pointing 1Password IdentityAgent in ~/.ssh/config at ~/.config/1password ###"
  TMP_SSH_CONFIG="$(mktemp)"
  CLEANUP_FILES+=("$TMP_SSH_CONFIG")
  sed -E "s#^([[:space:]]*IdentityAgent[[:space:]]+).*${OP_STALE_AGENT_RE}.*\$#\1~/.config/1password/agent.sock#" "$SSH_CONFIG" > "$TMP_SSH_CONFIG"
  # Write through the existing file so its 600 mode is kept.
  cat "$TMP_SSH_CONFIG" > "$SSH_CONFIG"
elif ! grep -q "IdentityAgent" "$SSH_CONFIG"; then
  echo "    ~/.ssh/config exists but names no IdentityAgent; add:" >&2
  echo "      Host *" >&2
  echo "        IdentityAgent ~/.config/1password/agent.sock" >&2
else
  echo "    ~/.ssh/config already names an IdentityAgent; leaving it alone."
fi

# ------------------------------------------------------------
# 8. Dotfiles
# ------------------------------------------------------------
# yadm clones over SSH; pre-seed known_hosts so the first
# connection to github.com doesn't prompt for host confirmation
# and hang in a non-interactive context. Pin GitHub's published
# ed25519 host key (https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints)
# instead of trusting unauthenticated `ssh-keyscan` output.
# $HOME/.ssh was created (mode 700) in step 7.
GITHUB_HOST_KEY="github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
# Add the pinned key only if that exact line is absent -- checking
# `ssh-keygen -F github.com` would skip even when the only entry
# is a stale or wrong key (e.g. an old RSA one).
if ! grep -qxF "$GITHUB_HOST_KEY" "$HOME/.ssh/known_hosts" 2>/dev/null; then
  echo "$GITHUB_HOST_KEY" >> "$HOME/.ssh/known_hosts"
fi
chmod 600 "$HOME/.ssh/known_hosts" 2>/dev/null || true

# Verify the key actually authenticates to GitHub before we rely
# on it for the yadm clone; a typo'd or not-yet-added key would
# otherwise surface as a confusing clone failure. GitHub always
# exits non-zero for `ssh -T` even on success, so check the
# banner text rather than the exit code.
echo "### Verifying GitHub SSH auth ###"
GITHUB_AUTH_OUTPUT="$(ssh -o BatchMode=yes -T git@github.com 2>&1 || true)"
if ! echo "$GITHUB_AUTH_OUTPUT" | grep -q "successfully authenticated"; then
  echo "    GitHub SSH auth failed via the 1Password agent." >&2
  echo "    Check that 1Password is running and unlocked with its SSH agent on" >&2
  echo "    (Settings -> Developer -> SSH agent), and that the key's public half" >&2
  echo "    is on the GitHub account owning $DOTFILES_REPO." >&2
  exit 1
fi
echo "    GitHub SSH auth OK."

echo "### Cloning dotfiles with yadm ###"
# yadm 3.x keeps its bare repo under XDG data (~/.local/share/yadm),
# while older versions used ~/.config/yadm. Check the real location
# so a re-run doesn't try to clone over an existing repo.
YADM_REPO_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/yadm/repo.git"
if [ ! -d "$YADM_REPO_DIR" ]; then
  YADM_REPO_DIR="$HOME/.config/yadm/repo.git"
fi

if [ -d "$YADM_REPO_DIR" ]; then
  echo "    yadm already bootstrapped."
  # Verify the remote is the repo we expect, and refuse to pull
  # over uncommitted local changes (yadm pull would fail or merge
  # in unpredictable ways).
  if ! yadm remote -v 2>/dev/null | grep -q "git@github.com:zzacong/dotfiles.git"; then
    echo "    Warning: yadm remote is not $DOTFILES_REPO; check with 'yadm remote -v'." >&2
  fi
  if [ -n "$(yadm status --porcelain 2>/dev/null)" ]; then
    echo "    Local yadm changes exist; NOT pulling. Review with 'yadm status'." >&2
  else
    # --ff-only: a divergent history is not something to resolve
    # unattended, and a fresh git has no pull.rebase/ff set, so a
    # plain `yadm pull` would abort with a config error.
    yadm pull --ff-only
    echo "    Pulled latest."
  fi
else
  # Only a fresh bootstrap needs this, and only for the two shell
  # startup files the dotfiles track: the oh-my-zsh installer wrote
  # a ~/.zshrc, and a fish that ran before the clone left its own
  # default config.fish. Those would collide with (and block) the
  # clone, so move them aside -- nothing is deleted, the originals
  # stay in $BACKUP_DIR. Files the dotfiles do not track (.profile,
  # .bashrc, ...) are left alone: the clone would never replace
  # them. On a re-run this block is skipped because both are already
  # yadm-managed (moving them would dirty the repo and leave you
  # without a ~/.zshrc).
  echo "### Moving existing shell startup files out of the way (backed up) ###"
  BACKUP_DIR="$HOME/.bootstrap-backup-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BACKUP_DIR"
  for file in .zshrc .config/fish/config.fish; do
    if [ -e "$HOME/$file" ]; then
      mkdir -p "$BACKUP_DIR/$(dirname "$file")"
      mv "$HOME/$file" "$BACKUP_DIR/$file"
    fi
  done
  if [ "$(ls -A "$BACKUP_DIR" 2>/dev/null)" ]; then
    echo "    Backed up to $BACKUP_DIR"
  else
    rmdir "$BACKUP_DIR"
  fi

  if yadm clone -b main "$DOTFILES_REPO"; then
    # yadm exits 0 even when local files differ from the repo and are
    # left unmodified, so check the tree before calling this done.
    LEFTOVER="$(yadm status --porcelain 2>/dev/null)"
    if [ -n "$LEFTOVER" ]; then
      echo "    yadm left these local files unmodified (they differ from the dotfiles):" >&2
      echo "$LEFTOVER" | sed 's/^/      /' >&2
      echo "    Review each with 'yadm diff <file>'. To take the dotfiles' versions," >&2
      echo "    back the files up, then run: yadm checkout \"\$HOME\"" >&2
      echo "    Then re-run this script." >&2
      exit 1
    fi
    echo "    Dotfiles cloned."
  else
    echo "    yadm clone failed (tracked file colliding with a shell default?); restore with:" >&2
    echo "      cp -a ${BACKUP_DIR:-?}/. \$HOME/" >&2
    exit 1
  fi
fi

# ------------------------------------------------------------
# 9. Agent instructions: opencode and pi share one AGENTS.md
# ------------------------------------------------------------
# Both agents read a global instructions file of their own, and both
# should say the same thing. The dotfiles (step 8) track the real file
# at ~/.agents/AGENTS.md, so these two are symlinks into it: editing
# that one file updates both agents. Neither link is yadm-tracked --
# it describes this Mac, not $HOME. If the clone did not bring the
# file, skip: neither agent is broken by a missing link, so the rest
# of the bootstrap should still land.
AGENTS_SOURCE="$HOME/.agents/AGENTS.md"
AGENTS_LINKS=(
  "$HOME/.config/opencode/AGENTS.md"
  "$HOME/.pi/agent/AGENTS.md"
)
if [ ! -f "$AGENTS_SOURCE" ]; then
  echo "    No $AGENTS_SOURCE yet; skipping agent links."
else
  echo "### Linking agent instructions to $AGENTS_SOURCE ###"
  for link in "${AGENTS_LINKS[@]}"; do
    mkdir -p "$(dirname "$link")"
    # Already correct: nothing to do. A re-run must leave it alone.
    if [ -L "$link" ] && [ "$(readlink "$link")" = "$AGENTS_SOURCE" ]; then
      continue
    fi
    # A stale link (an old path, a different checkout) holds no data,
    # so replace it in place.
    if [ -L "$link" ]; then
      rm -f "$link"
    # A real file here is rules someone wrote before this step existed.
    # Never delete it: move it into one backup dir per run.
    elif [ -e "$link" ]; then
      BOOTSTRAP_BACKUP_DIR="${BOOTSTRAP_BACKUP_DIR:-$HOME/.bootstrap-backup-$(date +%Y%m%d-%H%M%S)}"
      mkdir -p "$BOOTSTRAP_BACKUP_DIR/$(dirname "${link#$HOME/}")"
      mv "$link" "$BOOTSTRAP_BACKUP_DIR/${link#$HOME/}"
      echo "    Backed up $link to $BOOTSTRAP_BACKUP_DIR"
    fi
    ln -s "$AGENTS_SOURCE" "$link"
  done

  # Verify rather than assume, like every other step.
  MISSING=""
  for link in "${AGENTS_LINKS[@]}"; do
    if [ ! -L "$link" ] || [ "$(readlink "$link")" != "$AGENTS_SOURCE" ]; then
      echo "    $link does not point at $AGENTS_SOURCE" >&2
      MISSING="$MISSING $link"
    fi
  done
  if [ -n "$MISSING" ]; then
    echo "    Wrong agent links:$MISSING -- fix them, then re-run." >&2
    exit 1
  fi
fi

# ------------------------------------------------------------
# 10. Git config (baseline)
# ------------------------------------------------------------
# Runs after the yadm clone so a .gitconfig from the dotfiles is
# already the base and these values layer on top. `git config
# --global` is idempotent and leaves settings not named here
# untouched, so a re-run changes nothing once the values match.
# delta comes from the git-delta formula in step 2.
echo "### Writing baseline git config ###"
git config --global user.name "zzacong"
git config --global user.email "61817066+zzacong@users.noreply.github.com"
git config --global core.pager "delta"
git config --global interactive.diffFilter "delta --color-only"
git config --global delta.navigate "true"
git config --global merge.conflictStyle "zdiff3"

MISSING=""
for setting in \
  "user.name=zzacong" \
  "user.email=61817066+zzacong@users.noreply.github.com" \
  "core.pager=delta" \
  "interactive.diffFilter=delta --color-only" \
  "delta.navigate=true" \
  "merge.conflictStyle=zdiff3"; do
  key="${setting%%=*}"
  expected="${setting#*=}"
  if [ "$(git config --global --get "$key")" != "$expected" ]; then
    echo "    Unexpected value for $key" >&2
    MISSING="$MISSING $key"
  fi
done
if [ -n "$MISSING" ]; then
  echo "    Wrong git config:$MISSING -- check 'git config --global --list'." >&2
  exit 1
fi

# ------------------------------------------------------------
# 11. pnpm global CLIs
# ------------------------------------------------------------
# Runs after the yadm clone so a ~/.npmrc from the dotfiles is
# already in place for private scoped packages. pnpm is from brew
# and node from fnm, both installed above.
PNPM_GLOBALS=(
  @earendil-works/pi-coding-agent
  @zzacong/fleet
  agent-browser
  ccusage
  skills
  vercel
)
# pnpm 10+ refuses to run dependency build scripts unless they are
# allowlisted, and `pnpm add -g` still exits 0 when it skips them. That
# silently breaks agent-browser: its postinstall downloads the native
# binary and repoints the global bin symlink at it, so without it the
# install is left without that binary. The other three are only noise --
# @google/genai's preinstall and protobufjs's postinstall do nothing useful
# and esbuild finds its binary via optionalDependencies -- but approving
# them keeps the run quiet and matches the global allowBuilds on an
# already-provisioned Mac. --allow-build runs the scripts during this
# install and appends them to allowBuilds in
# $PNPM_HOME/global/<layout>/pnpm-workspace.yaml, so no path needs guessing.
PNPM_BUILDS=(
  agent-browser
  @google/genai
  esbuild
  protobufjs
)
PNPM_ALLOW_BUILD_FLAGS=()
for pkg in "${PNPM_BUILDS[@]}"; do
  PNPM_ALLOW_BUILD_FLAGS+=("--allow-build=$pkg")
done
# pnpm refuses a global install unless its bin dir is on PATH. The
# dotfiles' .zshrc adds it, but this script is not an interactive
# shell and never sources that file, so add it here.
export PATH="$HOME/Library/pnpm/bin:$PATH"
echo "### Installing pnpm global packages: ${PNPM_GLOBALS[*]} ###"
pnpm add -g "${PNPM_ALLOW_BUILD_FLAGS[@]}" "${PNPM_GLOBALS[@]}"

# Verify against pnpm's own installed list rather than `command -v`,
# so the check doesn't depend on the PATH export above.
echo "### Verifying pnpm global packages ###"
PNPM_GLOBAL_LIST="$(pnpm list -g --depth 0 2>/dev/null || true)"
MISSING=""
for pkg in "${PNPM_GLOBALS[@]}"; do
  if ! printf '%s\n' "$PNPM_GLOBAL_LIST" | grep -qF "$pkg"; then
    echo "    Missing global package: $pkg" >&2
    MISSING="$MISSING $pkg"
  fi
done
if [ -n "$MISSING" ]; then
  echo "    Missing:$MISSING -- fix the pnpm install, then re-run." >&2
  exit 1
fi

# ------------------------------------------------------------
# 12. Neovim plugins
# ------------------------------------------------------------
# Install the plugins listed in ~/.config/nvim/init.vim. This
# needs init.vim to exist (from the yadm clone above).
echo "### Installing neovim plugins via vim-plug ###"
if [ -f "$HOME/.config/nvim/init.vim" ]; then
  # Chicken-and-egg: init.vim is sourced at startup, before
  # vim-plug has installed anything, so a colorscheme that ships
  # in a plugin (onehalfdark comes from sonph/onehalf) errors out
  # with E185 on the very first run. Source init.vim from a
  # throwaway vimrc with errors silenced so the whole file is
  # registered and PlugInstall can finish; the next normal nvim
  # session then finds the theme. Any real config error still
  # surfaces when nvim is opened normally.
  PLUG_VIMRC="$(mktemp)"
  CLEANUP_FILES+=("$PLUG_VIMRC")
  printf 'silent! source %s\n' "$HOME/.config/nvim/init.vim" > "$PLUG_VIMRC"
  nvim --headless -u "$PLUG_VIMRC" +'PlugInstall --sync' +qa
else
  echo "    No ~/.config/nvim/init.vim found; skipping PlugInstall."
fi

# ------------------------------------------------------------
# 13. BlackHole virtual audio device (a system pkg, so it asks
#     for your password and needs a reboot)
# ------------------------------------------------------------
# Kept out of the cask batch in step 2 on purpose: a pkg install
# needs an admin password, and under `set -e` a declined prompt
# would kill the run before the dotfiles and tooling land.
BLACKHOLE_CASK="blackhole-2ch"
echo "### Installing $BLACKHOLE_CASK (system pkg; asks for your password) ###"
brew install --cask "$BLACKHOLE_CASK"
if ! brew list --cask "$BLACKHOLE_CASK" >/dev/null 2>&1; then
  echo "    Missing cask: $BLACKHOLE_CASK -- fix the brew install, then re-run." >&2
  exit 1
fi

echo ""
# ------------------------------------------------------------
# 14. Optional: extra GitHub SSH identities
# ------------------------------------------------------------
# Runs after the dotfiles clone, so the clone already used the
# current github.com identity. The wizard only adds ~/.ssh/config
# host aliases; it runs only when you say yes. Run from this repo
# when it's next to this script, otherwise fetch it from main.
read -r "ADD_GITHUB_HOSTS?Add extra GitHub SSH host aliases now? (y/N): " || ADD_GITHUB_HOSTS=""
if [[ "$ADD_GITHUB_HOSTS" == [Yy]* ]]; then
  if [ -f "${0:A:h}/setup-github-hosts.sh" ]; then
    zsh "${0:A:h}/setup-github-hosts.sh" || GITHUB_HOSTS_FAILED=1
  else
    zsh -c "$(curl -fsSL https://raw.githubusercontent.com/zzacong/vps-bootstrap/main/setup-github-hosts.sh)" || GITHUB_HOSTS_FAILED=1
  fi
  if [ -n "${GITHUB_HOSTS_FAILED:-}" ]; then
    echo "    GitHub host setup did not finish. Re-run it with: zsh setup-github-hosts.sh" >&2
  fi
fi

echo "### Final environment check ###"
for cmd in zsh nvim fd bat rg yazi ya yadm gh fnm fish node npm pnpm starship zoxide zig go cargo rustc resvg; do
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "    OK  $cmd"
  else
    echo "    MISSING $cmd" >&2
  fi
done
# oh-my-zsh is sourced from ~/.zshrc as a script, not a binary,
# so check for its directory.
if [ -d "$ZSH_DIR" ]; then
  echo "    OK  oh-my-zsh"
else
  echo "    MISSING oh-my-zsh" >&2
fi
# uv tools live in ~/.local/bin, which is added to PATH only by
# the dotfiles' shell config (.zshrc, fish) in an interactive shell.
for app in yt-dlp; do
  if [ -x "$HOME/.local/bin/$app" ]; then
    echo "    OK  $app (uv)"
  else
    echo "    MISSING $app" >&2
  fi
done
echo ""
echo "### New Mac setup done. Open a new Terminal window to start using fish. ###"
echo "    zsh stays the macOS login shell; SSH and 'zsh -c' still land there."
echo "    blackhole-2ch installs a virtual audio device; reboot before using it."
if [ -n "${BACKUP_DIR:-}" ]; then
  echo "    Shell startup files backed up from the move-aside live in: $BACKUP_DIR"
fi
