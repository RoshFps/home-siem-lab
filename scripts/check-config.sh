#!/usr/bin/env bash
# Checks the lab's settings before you start it: passwords, file permissions, versions and open ports.
# Read-only, needs no Docker, and never prints a password.
# Usage: scripts/check-config.sh [wazuh|web01|all]
set -uo pipefail
role=${1:-all}
case $role in wazuh|web01|all) ;; *) echo "usage: check-config.sh [wazuh|web01|all]"; exit 2 ;; esac
root=${LAB_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
fail=0
ok()   { echo "  ok   $*"; }
bad()  { echo "  FAIL $*"; fail=1; }

# Value of KEY in an env file, without quotes. The last one wins, as in Docker Compose.
value() { sed -n "s/^$2=//p" "$1" | tail -1 | tr -d '\r' | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"; }

# up-wazuh.sh loads .env as shell code, so an unquoted $, ;, & or space would break it or run a command.
shell_safe() { # shell_safe FILE KEY
  local raw; raw=$(sed -n "s/^$2=//p" "$1" | tail -1 | tr -d '\r')
  [[ $raw =~ ^\'[^\']*\'$ || $raw =~ ^[][A-Za-z0-9._!@%+=:,/^*?{}-]*$ ]]
}

strong() { # the Wazuh rule: 8-64 chars with upper, lower, digit and symbol
  local v=$1
  [[ ${#v} -ge 8 && ${#v} -le 64 && $v == *[[:upper:]]* && $v == *[[:lower:]]* && $v == *[[:digit:]]* && $v == *[^[:alnum:]]* ]]
}

check_env() { # check_env <stack> <password key>...
  local stack=$1 env="$root/$1/.env" key v mode seen=""; shift
  if [[ ! -f $env ]]; then bad "$stack/.env is missing: copy $stack/.env.example and fill it in"; return; fi
  mode=$(stat -c %a "$env")
  if [[ $mode == [46]00 ]]; then ok "$stack/.env is readable only by you"
  else bad "$stack/.env has mode $mode, so other users may read the passwords: chmod 600 $stack/.env"; fi
  if git -C "$root" ls-files --error-unmatch "$stack/.env" >/dev/null 2>&1; then
    bad "$stack/.env is tracked by git: run 'git rm --cached $stack/.env' and change every password in it"
  else ok "$stack/.env is not in git"; fi
  for key in "$@"; do
    v=$(value "$env" "$key")
    if [[ -z $v ]]; then bad "$stack: $key is empty"
    elif ! shell_safe "$env" "$key"; then bad "$stack: $key has a character the scripts cannot load: put it in single quotes or use . ! @ % + = - as symbols"
    elif ! strong "$v"; then bad "$stack: $key is too weak (8-64 chars with upper, lower, digit and symbol)"
    elif grep -qxF -- "$v" <<<"$seen"; then bad "$stack: $key repeats another password in this file"
    else ok "$stack: $key is set and strong"; fi
    seen+=$'\n'$v
  done
}

check_ports() { # every published port must name an address, so nothing listens on all interfaces by accident
  local file="$root/wazuh/docker-compose.yml" open
  open=$(awk '/^ +ports:/ {p=1; next} p && /^ +- / {gsub(/["'\'']/, ""); if ($2 !~ /^[0-9.]+:[0-9]+:[0-9]+/ || $2 ~ /^0\.0\.0\.0:/) print $2; next} p && /^ +#/ {next} {p=0}' "$file")
  if [[ -z $open ]]; then ok "wazuh: every port is bound to one address"
  else bad "wazuh: open on every interface: ${open//$'\n'/, }"; fi
}

check_versions() {
  local want name file v
  want=$(value "$root/wazuh/.env.example" WAZUH_VERSION)
  [[ -n $want ]] || { bad "wazuh/.env.example has no WAZUH_VERSION"; return; }
  for name in wazuh/.env web01/.env web01/.env.example; do
    file="$root/$name"
    [[ -f $file ]] || continue
    v=$(value "$file" WAZUH_VERSION)
    if [[ $v == "$want" ]]; then ok "$name uses Wazuh $want"; else bad "$name uses Wazuh '${v:-none}', but this repo is set up for $want"; fi
  done
  v=$(sed -n "s/.*WazuhVersion = '\([^']*\)'.*/\1/p" "$root/scripts/vm-install/05-windows-endpoint.ps1" | head -1)
  if [[ $v == "$want" ]]; then ok "the Windows agent script uses Wazuh $want"; else bad "the Windows agent script uses '${v:-the latest release}', but the manager is $want"; fi
}

echo "Checking the lab settings ($role)"
[[ $role == web01 ]] || { check_env wazuh INDEXER_PASSWORD DASHBOARD_PASSWORD API_PASSWORD ENROLL_PASSWORD; check_ports; }
[[ $role == wazuh ]] || check_env web01 ENROLL_PASSWORD
check_versions
if [[ -f $root/wazuh/.env && -f $root/web01/.env ]]; then
  if [[ $(value "$root/wazuh/.env" ENROLL_PASSWORD) == "$(value "$root/web01/.env" ENROLL_PASSWORD)" ]]; then
    ok "both stacks share the same enrollment password"
  else bad "ENROLL_PASSWORD differs between wazuh/.env and web01/.env, so web01 cannot enroll"; fi
fi
if [[ $fail -eq 0 ]]; then echo "Settings look good."; else echo "Fix the FAIL lines above."; exit 1; fi
