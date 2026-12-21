#!/usr/bin/env bash
# Oozie shell action (capture-output). Prints LAST_VALUE and NEXT_VALUE so the
# Sqoop import reads exactly the window (LAST_VALUE, NEXT_VALUE].
set -euo pipefail
JOB=$1
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
source "$HERE/env.conf"
BEELINE="${BEELINE:-beeline}"; SQOOP="${SQOOP:-sqoop}"

[[ $JOB =~ ^[a-z0-9_]+$ ]] || { echo "bad job name" >&2; exit 1; }
row=$("$BEELINE" -u "$HIVE_JDBC" --silent=true --showHeader=false --outputformat=dsv --delimiterForDSV='|' \
      -e "SELECT conn_alias, source_table, check_column, incremental_mode, last_value
          FROM ${CONFIG_TABLE} WHERE job_name = '${JOB}'")
IFS='|' read -r conn table col mode last <<<"$row"
[[ -n $conn ]] || { echo "job $JOB not found in $CONFIG_TABLE" >&2; exit 1; }

case $mode in
  APPEND)
    url=$(awk -F'|' -v a="$conn" '$1 == a {print $2}' "$HERE/connections.conf")
    user=$(awk -F'|' -v a="$conn" '$1 == a {print $3}' "$HERE/connections.conf")
    pwf=$(awk -F'|' -v a="$conn" '$1 == a {print $4}' "$HERE/connections.conf")
    next=$("$SQOOP" eval --connect "$url" --username "$user" --password-file "$pwf" \
           --query "SELECT MAX($col) FROM $table" 2>/dev/null | grep -Eo '[0-9]+' | tail -1)
    next=${next:-$last} ;;
  LASTMODIFIED)
    next=$(date -u '+%Y-%m-%d %H:%M:%S') ;;
  *) echo "job $JOB is not incremental" >&2; exit 1 ;;
esac

echo "LAST_VALUE=${last}"
echo "NEXT_VALUE=${next}"
