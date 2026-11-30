#!/bin/sh
set -eu

STRICT=0

usage() {
  cat <<'USAGE'
Usage:
  sh manage.sh check [--strict]
  sh manage.sh check all [--strict]
  sh manage.sh check shell [--strict]
  sh manage.sh check docs [--strict]
  sh manage.sh check json [--strict]
  sh manage.sh check js [--strict]
  sh manage.sh check i18n [--strict]
  sh manage.sh check secrets [--strict]
  sh manage.sh check remote [--strict]
  sh manage.sh check macos-preview [--strict]

Options:
  --strict  Fail instead of skipping when optional check tools (lua/luac, node,
            go, bwrap, msgfmt, shellcheck) are missing.
USAGE
}

handle_missing_tool() {
  msg="$1"
  if [ "$STRICT" = "1" ]; then
    echo "missing required tool (--strict): $msg" >&2
    return 1
  fi
  echo "skip: $msg" >&2
  return 0
}

list_shell_scripts() {
  for file in \
    scripts/stargate.sh \
    manage.sh \
    luci-app-stargate/root/usr/share/stargate/stargate.sh \
    luci-app-stargate/root/usr/share/stargate/dedup.sh \
    luci-app-stargate/root/usr/share/stargate/remote-control.sh \
    luci-app-stargate/root/etc/init.d/stargate \
    luci-app-stargate/root/etc/init.d/stargate-dedup \
    luci-app-stargate/root/etc/init.d/stargate-xray
  do
    printf '%s\n' "$file"
  done
  for file in luci-app-stargate/root/usr/share/stargate/lib/*.sh; do
    printf '%s\n' "$file"
  done
  find tools -path '*/node_modules' -prune -o -type f -name '*.sh' -print | sort
  find tests -type f -name '*.sh' -print | sort
}

check_shell() {
  list_shell_scripts | while IFS= read -r file; do
    sh -n "$file"
  done

  if command -v shellcheck >/dev/null 2>&1; then
    list_shell_scripts | while IFS= read -r file; do
      shellcheck -s sh -S error "$file"
    done
  else
    handle_missing_tool "shellcheck not found"
  fi

  (
    pycache_dir="$(mktemp -d "${TMPDIR:-/tmp}/stargate-pycache.XXXXXX")"
    trap 'rm -rf "$pycache_dir"' EXIT INT TERM
    PYTHONPYCACHEPREFIX="$pycache_dir" python3 -m py_compile tools/po2lmo.py tests/routing.py
  )

  find tests -type f -name '*.sh' | sort | while IFS= read -r file; do
    sh "$file"
  done

  if command -v luac >/dev/null 2>&1; then
    luac -p luci-app-stargate/luasrc/controller/stargate.lua
    luac -p luci-app-stargate/luasrc/model/stargate/common.lua
    find luci-app-stargate/luasrc/model/cbi/stargate -type f -name '*.lua' | sort | while IFS= read -r file; do
      luac -p "$file"
    done
  elif command -v lua >/dev/null 2>&1; then
    LUA_CHECK_FILE="luci-app-stargate/luasrc/controller/stargate.lua" lua -e 'assert(loadfile(os.getenv("LUA_CHECK_FILE")))'
    LUA_CHECK_FILE="luci-app-stargate/luasrc/model/stargate/common.lua" lua -e 'assert(loadfile(os.getenv("LUA_CHECK_FILE")))'
    find luci-app-stargate/luasrc/model/cbi/stargate -type f -name '*.lua' | sort | while IFS= read -r file; do
      LUA_CHECK_FILE="$file" lua -e 'assert(loadfile(os.getenv("LUA_CHECK_FILE")))'
    done
  elif command -v docker >/dev/null 2>&1 && docker image inspect nickblah/lua:5.1 >/dev/null 2>&1; then
    # Local fallback: reuse an already pulled Lua 5.1 image, never pull during check.
    docker run --rm -v "$PWD/luci-app-stargate/luasrc:/src:ro" nickblah/lua:5.1 sh -c '
      set -e
      luac -p /src/controller/stargate.lua
      luac -p /src/model/stargate/common.lua
      find /src/model/cbi/stargate -type f -name "*.lua" | while IFS= read -r file; do
        luac -p "$file"
      done
    '
  else
    handle_missing_tool "Lua syntax check requires lua/luac (install lua5.1 or pull nickblah/lua:5.1 for docker fallback)"
  fi
}

check_docs() {
  missing=0
  for file in \
    README.md \
    AGENTS.md \
    docs/README.md \
    docs/current.md \
    docs/changelog.md \
    docs/roadmap.md \
    docs/reference/architecture.md \
    docs/reference/luci-platform.md \
    docs/reference/deployment-notes.md \
    docs/reference/dedup.md \
    docs/reference/remote-access.md \
    docs/reference/netbird-exit-node.md \
    docs/reference/s20m-nftables-build.md \
    docs/reference/naming.md \
    .gitmodules \
    luci-app-stargate/Makefile \
    luci-app-stargate/luasrc/controller/stargate.lua \
    luci-app-stargate/root/etc/config/stargate \
    luci-app-stargate/root/usr/share/luci/menu.d/luci-app-stargate.json \
    luci-app-stargate/root/usr/share/rpcd/acl.d/luci-app-stargate.json \
    luci-app-stargate/root/usr/share/ucitrack/luci-app-stargate.json
  do
    if [ ! -f "$file" ]; then
      echo "missing: $file" >&2
      missing=1
    fi
  done
  for dir in \
    third_party/openwrt-passwall2 \
    third_party/sing-box \
    third_party/anytls-go
  do
    if [ ! -d "$dir" ]; then
      echo "missing: $dir" >&2
      missing=1
    fi
  done

  if ! python3 - <<'PY'
import os
import re
import sys
import urllib.parse

EXCLUDED_DIRS = {"third_party", ".git", ".local", "tmp", "node_modules", ".rpi", ".kilo"}
EXTERNAL_PREFIXES = ("http://", "https://", "mailto:", "tel:", "data:", "javascript:")
LINK_RE = re.compile(r'!?\[[^\]]*\]\(([^)]+)\)')
FENCE_RE = re.compile(r'^\s*(```|~~~)')

root = os.path.abspath(".")
broken = []

def iter_markdown_files(base):
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDED_DIRS)
        for name in sorted(filenames):
            if name.endswith(".md"):
                yield os.path.join(dirpath, name)

def strip_inline_code(line):
    return re.sub(r'`[^`]*`', '', line)

for md_path in iter_markdown_files(root):
    rel_md = os.path.relpath(md_path, root)
    md_dir = os.path.dirname(md_path)
    in_fence = False
    fence_marker = ""
    with open(md_path, "r", encoding="utf-8") as fh:
        for lineno, raw_line in enumerate(fh, 1):
            fence_match = FENCE_RE.match(raw_line)
            if fence_match:
                marker = fence_match.group(1)
                if not in_fence:
                    in_fence = True
                    fence_marker = marker
                elif marker == fence_marker:
                    in_fence = False
                    fence_marker = ""
                continue
            if in_fence:
                continue
            line = strip_inline_code(raw_line)
            for match in LINK_RE.finditer(line):
                target = match.group(1).strip()
                if not target:
                    continue
                if target.startswith("<") and ">" in target:
                    target = target[1:target.index(">")].strip()
                else:
                    # Drop optional title after whitespace: [text](path "title")
                    target = target.split()[0]
                if not target or target.startswith("#") or target.lower().startswith(EXTERNAL_PREFIXES):
                    continue
                path_part = target.split("#", 1)[0].split("?", 1)[0]
                if not path_part:
                    continue
                path_part = urllib.parse.unquote(path_part)
                if path_part.startswith("/"):
                    resolved = os.path.normpath(os.path.join(root, path_part.lstrip("/")))
                else:
                    resolved = os.path.normpath(os.path.join(md_dir, path_part))
                if not os.path.exists(resolved):
                    broken.append(f"{rel_md}:{lineno}: broken link -> {target}")

if broken:
    for item in broken:
        print(item, file=sys.stderr)
    sys.exit(1)
PY
  then
    missing=1
  fi

  return "$missing"
}

check_json() {
  find . \
    \( -path './third_party' -o -path './.git' -o -path './.local' -o -path './tmp' -o -path './.rpi' -o -path './.kilo' -o -path '*/node_modules' \) -prune \
    -o -type f -name '*.json' -print | sort | while IFS= read -r file; do
    python3 -m json.tool "$file" >/dev/null || {
      echo "invalid json: $file" >&2
      exit 1
    }
  done
}

check_macos_preview() {
  if ! command -v node >/dev/null 2>&1; then
    echo 'macos-preview browser checks require Node.js 20+; see tools/macos-preview/README.md' >&2
    return 1
  fi
  node tools/macos-preview/verify.cjs
}

check_js() {
  if command -v node >/dev/null 2>&1; then
    node --check tools/macos-preview/app.js
    node --check tools/macos-preview/verify.cjs
    node --check luci-app-stargate/htdocs/luci-static/resources/stargate-cbi.js
    node --check luci-app-stargate/htdocs/luci-static/resources/stargate-overview.js
    for file in luci-app-stargate/htdocs/luci-static/resources/view/stargate/*.js; do
      node --check "$file" >/dev/null
    done
  else
    handle_missing_tool "JS syntax check requires node"
  fi
}

check_i18n() {
  if command -v msgfmt >/dev/null 2>&1; then
    msgfmt -c -o /dev/null luci-app-stargate/po/zh-cn/stargate.po
  else
    handle_missing_tool "i18n gettext check requires msgfmt"
  fi
  (
    tmp_lmo="$(mktemp "${TMPDIR:-/tmp}/stargate.zh-cn.lmo.XXXXXX")"
    trap 'rm -f "$tmp_lmo"' EXIT INT TERM
    python3 tools/po2lmo.py luci-app-stargate/po/zh-cn/stargate.po "$tmp_lmo"
  )
}

check_secrets() {
  rg_bin=""
  if command -v rg >/dev/null 2>&1; then
    rg_bin="rg"
  fi

  if [ -n "$rg_bin" ]; then
    if "$rg_bin" -n -I \
      -e '192\.168\.[0-9]{1,3}\.[1-9][0-9]{0,2}' \
      -e '[0-9]{6,12}Qwe' \
      -e 'ssh''pass' \
      -e 'root@''192\.' \
      -e 'Bleach''Wrt' \
      -e 'R[0-9]{2}\.[0-9]{2}' \
      -e '-----''BEGIN .* PRIVATE KEY-----' \
      -e '/''home/[a-zA-Z0-9._-]+/' \
      --glob '!third_party/**' \
      --glob '!.git/**' \
      --glob '!.local/**' \
      --glob '!tmp/**' \
      --glob '!.rpi/**' \
      --glob '!.kilo/**' \
      --glob '!**/node_modules/**' \
      .; then
      echo "potential environment-specific secret or hardcoding found" >&2
      return 1
    fi
  else
    # Split literals the same way as the rg branch so this file never matches itself.
    secret_pattern='192\.168\.[0-9]{1,3}\.[1-9][0-9]{0,2}|[0-9]{6,12}Qwe|ssh''pass|root@''192\.|Bleach''Wrt|R[0-9]{2}\.[0-9]{2}|-----''BEGIN .* PRIVATE KEY-----|/''home/[a-zA-Z0-9._-]+/'
    if grep -r -E -n -I \
      --exclude-dir='third_party' \
      --exclude-dir='.git' \
      --exclude-dir='.local' \
      --exclude-dir='tmp' \
      --exclude-dir='.rpi' \
      --exclude-dir='.kilo' \
      --exclude-dir='node_modules' \
      -e "$secret_pattern" \
      .; then
      echo "potential environment-specific secret or hardcoding found" >&2
      return 1
    fi
  fi
}

check_remote() {
  for file in tools/remote-access/*.sh tools/remote-access/services/*.init tools/remote-access/tests/*.sh; do
    sh -n "$file"
  done
  if command -v go >/dev/null 2>&1; then
    (cd tools/remote-access && go test ./...)
  else
    handle_missing_tool "remote-access tests require go"
  fi
  if command -v bwrap >/dev/null 2>&1; then
    sh tools/remote-access/tests/installers.sh
  else
    handle_missing_tool "isolated installer tests require bwrap (bubblewrap)"
  fi
}

action=""
target=""
for arg in "$@"; do
  case "$arg" in
    --strict)
      STRICT=1
      ;;
    -h|--help|help)
      if [ -z "$action" ]; then
        action="help"
      else
        usage >&2
        exit 2
      fi
      ;;
    -*)
      echo "unknown option: $arg" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [ -z "$action" ]; then
        action="$arg"
      elif [ -z "$target" ]; then
        target="$arg"
      else
        usage >&2
        exit 2
      fi
      ;;
  esac
done

[ -n "$target" ] || target="all"

case "$action:$target" in
  check:all)
    check_shell
    check_docs
    check_json
    check_js
    check_i18n
    check_secrets
    check_remote
    ;;
  check:shell)
    check_shell
    ;;
  check:docs)
    check_docs
    ;;
  check:json)
    check_json
    ;;
  check:macos-preview)
    check_macos_preview
    ;;
  check:js)
    check_js
    ;;
  check:i18n)
    check_i18n
    ;;
  check:secrets)
    check_secrets
    ;;
  check:remote)
    check_remote
    ;;
  help:*|:all)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
