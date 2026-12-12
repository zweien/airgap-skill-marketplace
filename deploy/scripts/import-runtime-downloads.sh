#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1" || ! -f "$1.sha256" ]]; then
  echo "Usage: bash $0 <skill-runtime-downloads-YYYYMMDD-HHMMSS.tar.gz>" >&2
  echo "The matching .sha256 file must be next to the archive." >&2
  exit 1
fi

archive="$(realpath -- "$1")"
expected="$(awk 'NR == 1 {print $1}' "$archive.sha256")"
actual="$(sha256sum -- "$archive")"
if [[ ! "$expected" =~ ^[a-fA-F0-9]{64}$ || "${expected,,}" != "${actual%% *}" ]]; then
  echo "Runtime archive SHA-256 verification failed." >&2
  exit 1
fi

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
target="$repo/deploy/mirror-portal/runtime-downloads"
stage="$(mktemp -d)"
trap 'rm -rf -- "$stage"' EXIT
tar --extract --gzip --file "$archive" --directory "$stage" --no-same-owner --no-same-permissions
test -f "$stage/index.json"
(cd "$stage" && sha256sum --check --strict SHA256SUMS.txt)

mkdir -p "$target"
while IFS= read -r -d '' file; do
  relative="${file#"$stage/"}"
  if [[ "$relative" == index.json ]]; then
    continue
  fi
  install -D -m 0644 "$file" "$target/$relative.new"
  mv -f -- "$target/$relative.new" "$target/$relative"
done < <(find "$stage" -type f -print0)
install -m 0644 "$stage/index.json" "$target/index.json.new"
mv -f -- "$target/index.json.new" "$target/index.json"
echo "Runtime downloads imported into $target"
