#!/usr/bin/env bash
# Shared helpers. Requires bash >= 4 (associative arrays).

ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# Overridable so tests can stub the Hadoop CLIs.
BEELINE="${BEELINE:-beeline}"
SQOOP="${SQOOP:-sqoop}"
HDFS="${HDFS:-hdfs}"
OOZIE="${OOZIE:-oozie}"

log()  { printf '%s [%s] %s\n' "$(date -u +%H:%M:%S)" "${FUNCNAME[1]:-main}" "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

xml_escape() {
    local s=$1
    # Quoted replacements: bash >= 5.2 treats an unquoted & as "the matched text".
    s=${s//&/"&amp;"}; s=${s//</"&lt;"}; s=${s//>/"&gt;"}
    printf '%s' "$s"
}

# render TEMPLATE_FILE: replace every {{KEY}} with ${V[KEY]} (caller declares V).
render() {
    local out key
    out=$(<"$1")
    for key in "${!V[@]}"; do
        out=${out//"{{$key}}"/"${V[$key]}"}
    done
    if [[ $out =~ \{\{([A-Z_]+)\}\} ]]; then
        die "template $1: no value for {{${BASH_REMATCH[1]}}}"
    fi
    printf '%s\n' "$out"
}

# Load the pipe-delimited config export. Fills global arrays:
#   COLS (header names) and ROWS (raw lines). Rejects rows with a wrong field count.
load_config() {
    local file=$1 line n=0 nf
    [[ -f $file ]] || die "config not found: $file"
    COLS=(); ROWS=()
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        [[ -z $line || $line == \#* ]] && continue
        if ((n++ == 0)); then IFS='|' read -r -a COLS <<<"$line"; continue; fi
        nf=$(awk -F'|' '{print NF}' <<<"$line")
        ((nf == ${#COLS[@]})) || die "$file line $n: expected ${#COLS[@]} fields, got $nf: $line"
        ROWS+=("$line")
    done <"$file"
}

# row_to_assoc LINE: fill global associative array R from one config line.
row_to_assoc() {
    local -a vals
    local i
    IFS='|' read -r -a vals <<<"$1|"   # trailing | keeps a final empty field
    R=()
    # shellcheck disable=SC2034  # R is the output, read by the caller
    for i in "${!COLS[@]}"; do R[${COLS[$i]}]="${vals[$i]:-}"; done
}

# conn_field ALIAS INDEX: field from conf/connections.conf (1=url 2=user 3=password_file).
conn_field() {
    local file="${CONNECTIONS:-$ROOT_DIR/config/connections.conf}"
    awk -F'|' -v a="$1" -v i="$2" '!/^#/ && $1 == a {print $(i + 1); found=1} END {exit !found}' "$file"
}
