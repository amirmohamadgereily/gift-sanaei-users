#!/usr/bin/env bash
# Installer for gift-sanaei-users (Sanaei 3x-ui gift tool).
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_GITHUB_USERNAME/gift-sanaei-users/main/install.sh)
#   bash <(curl -fsSL .../install.sh) update
#   bash <(curl -fsSL .../install.sh) uninstall [--purge]
#
# Environment overrides:
#   GIFT_REF=v1.0.0        Install a tag/branch/commit instead of "main"
#   GIFT_BASE_URL=https://mirror.example/path
#                          Download gift_expiration.sh from another location (mirror)
set -Eeuo pipefail
umask 022

REPO="YOUR_GITHUB_USERNAME/gift-sanaei-users"
REF="${GIFT_REF:-main}"
BASE_URL="${GIFT_BASE_URL:-https://raw.githubusercontent.com/$REPO/$REF}"
DEST="/usr/local/bin/gift-sanaei-users"
TMP=""

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
  if [[ -n "$TMP" && -f "$TMP" ]]; then rm -f -- "$TMP"; fi
}
trap cleanup EXIT

usage() {
  cat <<'USAGE'
Usage: install.sh [install|update|uninstall [--purge]]

  install      Download and install /usr/local/bin/gift-sanaei-users (default)
  update       Same as install; replaces the installed copy with the latest one
  uninstall    Run "gift-sanaei-users --uninstall" (add --purge to also delete state/log)
USAGE
}

ACTION="${1:-install}"
case "$ACTION" in
  install|update) ;;
  uninstall)
    shift
    [[ -x "$DEST" ]] || die "gift-sanaei-users is not installed at $DEST."
    exec "$DEST" --uninstall "$@"
    ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

((EUID == 0)) || die 'Run as root (use: curl -fsSL <install.sh URL> | sudo bash).'
if [[ "$BASE_URL" == *YOUR_GITHUB_USERNAME* ]]; then
  die 'install.sh still contains the placeholder YOUR_GITHUB_USERNAME. Replace it with your GitHub username first.'
fi
command -v curl >/dev/null 2>&1 || die 'curl is required (apt install curl).'

TMP="$(mktemp)"
printf 'Downloading %s/gift_expiration.sh ...\n' "$BASE_URL"
curl -fsSL --connect-timeout 10 --max-time 120 "$BASE_URL/gift_expiration.sh" -o "$TMP" \
  || die 'Download failed. Check the repository name, that it is public, and that this server can reach the URL.'

[[ -s "$TMP" ]] || die 'Downloaded file is empty.'
[[ "$(head -n 1 "$TMP")" == '#!/usr/bin/env bash' ]] || die 'Downloaded file does not look like the gift_expiration.sh script.'
bash -n "$TMP" || die 'Downloaded script has a syntax error; nothing was installed.'

WAS_INSTALLED=0
[[ -e "$DEST" ]] && WAS_INSTALLED=1
install -m 0755 -o root -g root "$TMP" "$DEST"

if ((WAS_INSTALLED)); then printf 'Updated: %s\n' "$DEST"; else printf 'Installed: %s\n' "$DEST"; fi
cat <<'DONE'

Next steps:
  sudo gift-sanaei-users                 interactive menu
  sudo gift-sanaei-users 7 --dry-run     preview adding 7 days (no changes)
  sudo gift-sanaei-users --help          all options
  sudo gift-sanaei-users --uninstall     remove the command
DONE
