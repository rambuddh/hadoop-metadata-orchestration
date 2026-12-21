#!/usr/bin/env bash
# Oozie shell action: persist the new watermark after a successful import.
set -euo pipefail
JOB=$1
NEXT=$2
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
source "$HERE/env.conf"
BEELINE="${BEELINE:-beeline}"

[[ $JOB =~ ^[a-z0-9_]+$ ]] || { echo "bad job name" >&2; exit 1; }
[[ $NEXT =~ ^[0-9:\ -]+$ ]] || { echo "refusing unexpected watermark value: $NEXT" >&2; exit 1; }
"$BEELINE" -u "$HIVE_JDBC" --silent=true \
  -e "UPDATE ${CONFIG_TABLE} SET last_value = '${NEXT}' WHERE job_name = '${JOB}'"
echo "watermark for $JOB -> $NEXT"
