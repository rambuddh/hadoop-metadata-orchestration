#!/usr/bin/env bash
# Upload generated apps to HDFS and (re)submit their Oozie coordinators.
#
#   bin/deploy.sh [--build build] [--job NAME] [--dry-run]
#
# Idempotent: a running coordinator with the same name is killed and replaced.
# Flume agents are config-only here; roll them out with start_agent.sh on the edge nodes.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
# shellcheck source=/dev/null
source "${ENV_CONF:-$ROOT_DIR/config/env.conf}"

BUILD="$ROOT_DIR/build"; ONLY=""; DRY_RUN=false
while (($#)); do
    case $1 in
        --build) BUILD=$2; shift 2 ;;
        --job) ONLY=$2; shift 2 ;;
        --dry-run) DRY_RUN=true; shift ;;
        *) die "unknown argument: $1" ;;
    esac
done
[[ -f $BUILD/manifest.txt ]] || die "no $BUILD/manifest.txt: run bin/generate.sh first"

run() { if $DRY_RUN; then printf '+ %s\n' "$*"; else "$@"; fi; }

while IFS='|' read -r type job; do
    [[ -n $ONLY && $job != "$ONLY" ]] && continue
    [[ $type == SQOOP_IMPORT ]] || { log "skip $job ($type: deploy the agent config on edge nodes)"; continue; }
    app="$APPS_ROOT/$job"
    run "$HDFS" dfs -mkdir -p "$app"
    run "$HDFS" dfs -put -f "$BUILD/$job/"* "$app/"
    if ! $DRY_RUN; then
        existing=$("$OOZIE" jobs -oozie "$OOZIE_URL" -jobtype coordinator -len 1000 \
                   -filter "name=coord_$job;status=RUNNING" 2>/dev/null | awk '/-C$/ || /-C /{print $1}' || true)
        for id in $existing; do run "$OOZIE" job -oozie "$OOZIE_URL" -kill "$id"; done
    fi
    run "$OOZIE" job -oozie "$OOZIE_URL" -config "$BUILD/$job/job.properties" -run
    log "deployed $job"
done <"$BUILD/manifest.txt"
