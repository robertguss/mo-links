#!/usr/bin/env bash
set -euo pipefail

read -rsp "New mo-links owner password: " RAW_PW
echo ""
read -rsp "Confirm owner password: " RAW_PW_CONFIRM
echo ""
if [ -z "$RAW_PW" ] || [ "$RAW_PW" != "$RAW_PW_CONFIRM" ]; then
  echo "Passwords did not match or were empty." >&2
  exit 1
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

cat <<'EOF' > "$TMP_DIR/hash-owner.mo"
module HashOwner
use Crypto
fn main(env: Env, rng: SecureRandom, console: Console)
  pw = env.get("RAW_PW") or ""
  case Crypto.hash_password(pw, rng.bytes(16))
    Ok(h): console.print(h)
    Error(e): console.error(e.to_text)
  end
end
EOF

PW_HASH=$(RAW_PW="$RAW_PW" ~/.local/bin/mo run "$TMP_DIR/hash-owner.mo")
~/.local/bin/fnox -c /etc/mo-links/fnox.toml --no-daemon set MO_LINKS_OWNER_PASSWORD_HASH "$PW_HASH" >/dev/null
~/.local/bin/fnox -c /etc/mo-links/fnox.toml --no-daemon check
sudo systemctl restart mo-links
sudo systemctl is-active mo-links
echo "Owner password updated in fnox and mo-links restarted."
