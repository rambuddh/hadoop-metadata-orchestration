#!/usr/bin/env bash
# Generate Oozie apps (Sqoop) and Flume agent configs from the job config table export.
#
#   bin/generate.sh [--config config/jobs.psv] [--out build] [--job NAME]
#
# Every enabled row is validated first; invalid rows are reported with all their
# problems and skipped; valid rows are still generated. Exit status is
# non-zero if any enabled row is invalid, so CI can gate on it.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"

CONFIG="$ROOT_DIR/config/jobs.psv"
OUT="$ROOT_DIR/build"
ONLY=""
while (($#)); do
    case $1 in
        --config) CONFIG=$2; shift 2 ;;
        --out) OUT=$2; shift 2 ;;
        --job) ONLY=$2; shift 2 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

ENV_CONF="${ENV_CONF:-$ROOT_DIR/config/env.conf}"
# shellcheck source=/dev/null
source "$ENV_CONF"
START_TIME="${START_TIME:-$(date -u +%Y-%m-%dT%H:00Z)}"
declare -A R V
declare -a COLS ROWS

# validate: print one line per problem with the current row R.
validate() {
    local j=${R[job_name]}
    [[ $j =~ ^[a-z0-9_]+$ ]] || echo "job_name '$j' must match [a-z0-9_]+"
    [[ -n ${R[target_dir]} && ${R[target_dir]} == /* ]] || echo "target_dir must be an absolute HDFS path"
    [[ ${R[owner_email]} == *@* ]] || echo "owner_email is required"
    case ${R[job_type]} in
    SQOOP_IMPORT)
        [[ -n ${R[conn_alias]} ]] && ! conn_field "${R[conn_alias]}" 1 >/dev/null 2>&1 &&
            echo "conn_alias '${R[conn_alias]}' not in connections.conf"
        [[ -n ${R[conn_alias]} ]] || echo "conn_alias is required"
        [[ ${R[source_table]} =~ ^[A-Za-z0-9_.]+$ ]] || echo "source_table '${R[source_table]}' is invalid"
        [[ ${R[num_mappers]} =~ ^[1-9][0-9]*$ ]] || echo "num_mappers must be a positive integer"
        [[ ${R[num_mappers]:-1} == 1 || -n ${R[split_by]} ]] || echo "split_by is required when num_mappers > 1"
        [[ ${R[file_format]} =~ ^(parquet|avro|text)$ ]] || echo "file_format must be parquet, avro or text"
        [[ $(wc -w <<<"${R[schedule_cron]}") -eq 5 ]] || echo "schedule_cron must have 5 fields"
        case ${R[incremental_mode]} in
            NONE) ;;
            APPEND|LASTMODIFIED)
                [[ ${R[check_column]} =~ ^[A-Za-z0-9_]+$ ]] || echo "check_column is required for ${R[incremental_mode]}"
                [[ -n ${R[last_value]} ]] || echo "last_value (initial watermark) is required for ${R[incremental_mode]}" ;;
            *) echo "incremental_mode must be NONE, APPEND or LASTMODIFIED" ;;
        esac ;;
    FLUME_SPOOL)
        [[ ${R[spool_dir]} == /* ]] || echo "spool_dir must be an absolute path" ;;
    *) echo "job_type '${R[job_type]}' must be SQOOP_IMPORT or FLUME_SPOOL" ;;
    esac
}

arg() { printf '            <arg>%s</arg>\n' "$(xml_escape "$1")"; }

sqoop_args() {
    local mode=${R[incremental_mode]} col=${R[check_column]} target where=""
    local last="\${wf:actionData('get-watermark')['LAST_VALUE']}"
    local next="\${wf:actionData('get-watermark')['NEXT_VALUE']}"
    case $mode in
        APPEND)       where="$col > $last AND $col <= $next" ;;
        LASTMODIFIED) where="$col > TIMESTAMP '$last' AND $col <= TIMESTAMP '$next'" ;;
    esac
    arg import
    arg "-Dmapreduce.job.queuename=\${queueName}"
    arg --connect;       arg "$(conn_field "${R[conn_alias]}" 1)"
    arg --username;      arg "$(conn_field "${R[conn_alias]}" 2)"
    arg --password-file; arg "$(conn_field "${R[conn_alias]}" 3)"
    arg --table;         arg "${R[source_table]}"
    [[ -n $where ]] && { arg --where; arg "$where"; }
    arg --target-dir;    arg "$(target_dir)"
    arg --num-mappers;   arg "${R[num_mappers]}"
    [[ -n ${R[split_by]} ]] && { arg --split-by; arg "${R[split_by]}"; }
    case ${R[file_format]} in
        parquet) arg --as-parquetfile ;;
        avro)    arg --as-avrodatafile ;;
        text)    arg --as-textfile; arg --fields-terminated-by; arg '\001' ;;
    esac
    return 0
}

# Incremental loads land in a per-run batch directory (re-runs overwrite only their
# own batch); full refreshes replace the whole directory.
target_dir() {
    if [[ ${R[incremental_mode]} == NONE ]]; then echo "${R[target_dir]}"
    else echo "${R[target_dir]}/batch=\${batchId}"; fi
}

gen_sqoop() {
    local dir=$1 incremental=false
    [[ ${R[incremental_mode]} != NONE ]] && incremental=true
    V=([JOB_NAME]="${R[job_name]}" [OWNER_EMAIL]="$(xml_escape "${R[owner_email]}")"
       [SCHEDULE_CRON]="${R[schedule_cron]}" [NAME_NODE]="$NAME_NODE" [JOB_TRACKER]="$JOB_TRACKER"
       [QUEUE]="${R[queue]:-default}" [APP_PATH]="$APPS_ROOT/${R[job_name]}" [START_TIME]="$START_TIME"
       [PREPARE_DELETE]="$(target_dir)")
    V[SQOOP_ARGS]=$(sqoop_args)
    if $incremental; then
        V[START_NODE]="get-watermark"; V[AFTER_IMPORT]="set-watermark"
        V[WATERMARK_GET]=$(render "$ROOT_DIR/templates/watermark_get.xml.tmpl")
        V[WATERMARK_SET]=$(render "$ROOT_DIR/templates/watermark_set.xml.tmpl")
        cp "$ROOT_DIR/lib/get_watermark.sh" "$ROOT_DIR/lib/set_watermark.sh" "$dir/"
        chmod +x "$dir/get_watermark.sh" "$dir/set_watermark.sh"
        cp "$ENV_CONF" "$dir/env.conf"
        cp "${CONNECTIONS:-$ROOT_DIR/config/connections.conf}" "$dir/connections.conf"
    else
        V[START_NODE]="sqoop-import"; V[AFTER_IMPORT]="end"; V[WATERMARK_GET]=""; V[WATERMARK_SET]=""
    fi
    render "$ROOT_DIR/templates/sqoop_workflow.xml.tmpl" >"$dir/workflow.xml"
    render "$ROOT_DIR/templates/coordinator.xml.tmpl" >"$dir/coordinator.xml"
    render "$ROOT_DIR/templates/job.properties.tmpl" >"$dir/job.properties"
}

gen_flume() {
    local dir=$1
    V=([JOB_NAME]="${R[job_name]}" [AGENT]="agent_${R[job_name]}" [SPOOL_DIR]="${R[spool_dir]}"
       [NAME_NODE]="$NAME_NODE" [TARGET_DIR]="${R[target_dir]}")
    render "$ROOT_DIR/templates/flume_agent.conf.tmpl" >"$dir/flume.conf"
    cat >"$dir/start_agent.sh" <<SH
#!/usr/bin/env bash
# Generated: start the Flume agent for ${R[job_name]}.
exec "$FLUME_HOME/bin/flume-ng" agent --name agent_${R[job_name]} \\
  --conf "$FLUME_HOME/conf" --conf-file "\$(dirname "\$0")/flume.conf"
SH
    chmod +x "$dir/start_agent.sh"
}

load_config "$CONFIG"
mkdir -p "$OUT"
: >"$OUT/manifest.txt"
generated=0 invalid=0 skipped=0
for line in "${ROWS[@]}"; do
    row_to_assoc "$line"
    [[ -n $ONLY && ${R[job_name]} != "$ONLY" ]] && continue
    if [[ ${R[enabled],,} != true ]]; then
        skipped=$((skipped + 1)); continue
    fi
    problems=$(validate)
    if [[ -n $problems ]]; then
        invalid=$((invalid + 1))
        printf 'INVALID %s:\n%s\n' "${R[job_name]}" "$(sed 's/^/  - /' <<<"$problems")" >&2
        continue
    fi
    dir="$OUT/${R[job_name]}"
    rm -rf "$dir"; mkdir -p "$dir"
    case ${R[job_type]} in
        SQOOP_IMPORT) gen_sqoop "$dir" ;;
        FLUME_SPOOL)  gen_flume "$dir" ;;
    esac
    printf '%s|%s\n' "${R[job_type]}" "${R[job_name]}" >>"$OUT/manifest.txt"
    generated=$((generated + 1))
done
log "generated=$generated skipped(disabled)=$skipped invalid=$invalid -> $OUT"
((invalid == 0))
