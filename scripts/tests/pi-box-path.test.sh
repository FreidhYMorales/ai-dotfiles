#!/usr/bin/env bash
# The box must keep the host tool directories it can see (/usr, /opt) so
# toolchains outside /usr/bin (rustup's /usr/local/cargo/bin on CI) still run,
# without handing it PATH entries under HOME.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home/bin" "$tmp/project"
printf '#!/usr/bin/env bash\nprintf "%%s\\\\n" "$@"\n' >"$tmp/bin/bwrap"
chmod +x "$tmp/bin/bwrap"

output=$(cd "$tmp/project" && HOME="$tmp/home" PI_BOX_NETWORK=none \
  PATH="$tmp/bin:$tmp/home/bin:/opt/toolchain/bin:/usr/local/cargo/bin:/usr/bin:/usr/bin" \
  bash "$root/bin/pi-box" -- bash -c true)

expected="$tmp/home/.pi/agent/bin:/opt/toolchain/bin:/usr/local/cargo/bin:/usr/bin:/usr/local/bin"
[[ $output == *$'--setenv\nPATH\n'"$expected"$'\n'* ]] || {
  echo 'FAIL: the box PATH does not keep the visible host tool directories'
  exit 1
}
[[ $output != *"$tmp/home/bin"* ]] || {
  echo 'FAIL: the box PATH keeps a directory under HOME'
  exit 1
}
echo 'PASS: the box PATH keeps /usr and /opt entries and drops HOME'
