#!/usr/bin/env bash
# Export the Hive config table to config/jobs.psv (input of generate.sh).
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
source "$ROOT_DIR/config/env.conf"
OUT="${1:-$ROOT_DIR/config/jobs.psv}"

"$BEELINE" -u "$HIVE_JDBC" --silent=true --showHeader=true --outputformat=dsv --delimiterForDSV='|' \
  --nullemptystring=true \
  -e "SELECT job_name, job_type, enabled, conn_alias, source_table, split_by, num_mappers,
             incremental_mode, check_column, last_value, spool_dir, target_db, target_table,
             target_dir, file_format, schedule_cron, queue, owner_email
      FROM ${CONFIG_TABLE} ORDER BY job_name" >"$OUT.tmp"
mv "$OUT.tmp" "$OUT"
log "exported $(($(wc -l <"$OUT") - 1)) job(s) to $OUT"
