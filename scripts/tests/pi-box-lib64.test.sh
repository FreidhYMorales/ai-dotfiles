#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home" "$tmp/project"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@"\n' >"$tmp/bin/bwrap"
chmod +x "$tmp/bin/bwrap"

output=$(cd "$tmp/project" && HOME="$tmp/home" PI_BOX_NETWORK=none \
  PATH="$tmp/bin:$PATH" bash "$root/bin/pi-box" -- bash -c true)

[[ $output == *$'--symlink\nusr/lib64\n/lib64\n'* ]] || {
  echo 'FAIL: pi-box does not map /lib64 to /usr/lib64'
  exit 1
}
echo 'PASS: pi-box maps /lib64 to /usr/lib64'
