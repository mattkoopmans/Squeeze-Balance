#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PLUGIN_DIR="${ROOT_DIR}/SqueezeBalance"
INSTALL_XML="${PLUGIN_DIR}/install.xml"
REPO_XML="${ROOT_DIR}/repo.xml"
OUT_DIR="${ROOT_DIR}/dist"
UPDATE_REPO_XML=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --update-repo-xml)
      UPDATE_REPO_XML=1
      shift
      ;;
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--out-dir DIR] [--update-repo-xml]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

VERSION="$(python3 - "$INSTALL_XML" <<'PY'
import sys, xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
v = tree.getroot().findtext('version')
if not v:
    raise SystemExit('Missing <version> in install.xml')
print(v.strip())
PY
)"

mkdir -p "$OUT_DIR"
ZIP_NAME="SqueezeBalance-${VERSION}.zip"
ZIP_PATH="${OUT_DIR}/${ZIP_NAME}"
rm -f "$ZIP_PATH"

# Build from inside SqueezeBalance/ so install.xml sits at the root of the ZIP
# (required by Slim::Utils::PluginDownloader).
(
  cd "$PLUGIN_DIR"
  zip -r -X "$ZIP_PATH" . \
    -x '*.DS_Store' \
    -x '*.swp' \
    -x '*~' \
    -x '*/__pycache__/*'
)

if command -v sha1sum >/dev/null 2>&1; then
  SHA1="$(sha1sum "$ZIP_PATH" | awk '{print $1}')"
elif command -v shasum >/dev/null 2>&1; then
  SHA1="$(shasum -a 1 "$ZIP_PATH" | awk '{print $1}')"
else
  SHA1="$(python3 -c "import hashlib,sys; print(hashlib.sha1(open(sys.argv[1],'rb').read()).hexdigest())" "$ZIP_PATH")"
fi

echo "Built: ${ZIP_PATH}"
echo "Version: ${VERSION}"
echo "SHA-1: ${SHA1}"

if [[ "$UPDATE_REPO_XML" -eq 1 ]]; then
  python3 - "$REPO_XML" "$VERSION" "$SHA1" <<'PY'
import re, sys
path, version, sha1 = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, 'r', encoding='utf-8') as f:
    text = f.read()
text = re.sub(r'(<plugin\s+name="SqueezeBalance"[^>]*?version=")[^"]+(")', rf'\g<1>{version}\2', text, count=1)
text = re.sub(r'(<url>)[^<]+(</url>)', rf'\g<1>https://github.com/mattkoopmans/Squeeze-Balance/releases/download/v{version}/SqueezeBalance-{version}.zip\2', text, count=1)
text = re.sub(r'(<sha>)[^<]*(</sha>)', rf'\g<1>{sha1}\2', text, count=1)
with open(path, 'w', encoding='utf-8') as f:
    f.write(text)
PY
  echo "Updated: ${REPO_XML}"
fi
