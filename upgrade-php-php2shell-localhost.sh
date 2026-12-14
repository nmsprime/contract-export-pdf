#!/usr/bin/env bash
# Upgrade Surý/PPA PHP on Ubuntu Noble to PHP2Shell-fixed releases (CVE-2026-109618/619).
# Targets: PHP 8.3.36+, 8.4.27+, 8.5.12+ via https://packages.sury.org/php/
#
# Usage: sudo ./upgrade-php-php2shell-localhost.sh

set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C LANG=C

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

SURY_LIST=/etc/apt/sources.list.d/sury-php.list
SURY_KEY=/usr/share/keyrings/deb.sury.org-php.gpg
SURY_PIN=/etc/apt/preferences.d/99-sury-php.pref

# Legacy meta packages (json is built into PHP; apt cannot install these on Surý)
VIRTUAL_PKGS=(
  php8.3-json php8.4-json php8.5-json
)

is_virtual_php_pkg() {
  local p=$1
  for v in "${VIRTUAL_PKGS[@]}"; do
    [[ "$p" == "$v" ]] && return 0
  done
  return 1
}

has_install_candidate() {
  local p=$1 cand
  # English Candidate: or German Installationskandidat:
  cand=$(apt-cache policy "$p" 2>/dev/null | awk '/Candidate:|Installationskandidat:/ {print $2; exit}')
  [[ -n "$cand" && "$cand" != "(none)" && "$cand" != "(keine)" ]]
}

echo "==> PHP versions before"
for bin in php php8.3 php8.4 php8.5; do
  if command -v "$bin" >/dev/null 2>&1; then
    echo "    $bin: $($bin -r 'echo PHP_VERSION;' 2>/dev/null || echo '?')"
  fi
done

echo "==> Ensure packages.sury.org repository (preferred over Launchpad PPA)"
install -d -m 0755 /usr/share/keyrings /etc/apt/preferences.d
curl -sSLo "$SURY_KEY" https://packages.sury.org/php/apt.gpg
chmod 0644 "$SURY_KEY"
cat >"$SURY_LIST" <<EOF
deb [signed-by=${SURY_KEY}] https://packages.sury.org/php/ noble main
EOF
cat >"$SURY_PIN" <<'EOF'
Package: php8.* libapache2-mod-php8.* libphp8.*
Pin: origin packages.sury.org
Pin-Priority: 1001
EOF

echo "==> Refresh package index (Launchpad PPA 503 warnings are OK if Surý succeeds)"
apt-get update -qq || apt-get update

echo "==> Collect installed PHP packages (skip virtual php8.x-json)"
INSTALLED_PHP=()
while IFS= read -r p; do
  [[ -n "$p" ]] || continue
  is_virtual_php_pkg "$p" && continue
  has_install_candidate "$p" || continue
  INSTALLED_PHP+=("$p")
done < <(dpkg-query -W -f='${Package}\n' 'php8.*' 'libapache2-mod-php8.*' 'libphp8.*' 2>/dev/null | sort -u)

PKGS=(
  php8.3 php8.3-cli php8.3-common libapache2-mod-php8.3
  php8.4 php8.4-cli php8.4-common libapache2-mod-php8.4
  php8.5 php8.5-cli php8.5-common libapache2-mod-php8.5
)

declare -A seen=()
UNIQUE=()
for p in "${PKGS[@]}" "${INSTALLED_PHP[@]:-}"; do
  [[ -n "${p:-}" ]] || continue
  is_virtual_php_pkg "$p" && continue
  has_install_candidate "$p" || continue
  [[ -n "${seen[$p]+x}" ]] && continue
  seen[$p]=1
  UNIQUE+=("$p")
done

if ((${#UNIQUE[@]} == 0)); then
  echo "==> Fallback: upgrade core PHP packages only" >&2
  UNIQUE=("${PKGS[@]}")
fi

echo "==> Upgrade ${#UNIQUE[@]} packages from Surý"
apt-get install -y --only-upgrade "${UNIQUE[@]}"

echo "==> Restart Apache if present"
if systemctl is-enabled apache2 &>/dev/null; then
  systemctl restart apache2
  echo "    apache2: $(systemctl is-active apache2)"
fi

for svc in php8.3-fpm php8.4-fpm php8.5-fpm; do
  if systemctl is-enabled "$svc" &>/dev/null; then
    systemctl restart "$svc"
    echo "    $svc: $(systemctl is-active "$svc")"
  fi
done

echo "==> PHP versions after (need 8.3.36+, 8.4.27+, 8.5.12+)"
FAIL=0
check_min() {
  local label=$1 want=$2
  local ver
  ver=$("$label" -r 'echo PHP_VERSION;' 2>/dev/null) || return 0
  if dpkg --compare-versions "$ver" lt "$want"; then
    echo "    FAIL $label: $ver (want >= $want)"
    FAIL=1
  else
    echo "    OK   $label: $ver"
  fi
}

command -v php8.3 >/dev/null && check_min php8.3 8.3.36
command -v php8.4 >/dev/null && check_min php8.4 8.4.27
command -v php8.5 >/dev/null && check_min php8.5 8.5.12
command -v php >/dev/null && check_min php 8.5.12

if apache2ctl -M 2>/dev/null | grep -q php_module; then
  echo "    Apache mod_php enabled: $(ls /etc/apache2/mods-enabled/php*.load 2>/dev/null | xargs -n1 basename | tr '\n' ' ')"
fi

if ((FAIL)); then
  echo "==> Some versions still below fixed release. Try: apt-cache policy php8.5-cli" >&2
  exit 1
fi

echo "==> Done."
