#!/bin/sh
set -eu
base=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
backup=${1:?backup directory required}
. "$base/installer-common.sh"
sg_begin luci
sg_validate_backup
sg_stage_backup
sg_allowed_paths | while IFS= read -r path; do
  [ -n "$path" ] || continue
  rm -f "/$path.next"
done
sg_apply_staged_backup
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache* /tmp/luci-cache /tmp/rpcdcache
echo 'Remote-access LuCI files restored to their pre-install state.'
