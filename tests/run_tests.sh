#!/usr/bin/env bash
# Plain-bash test suite: bash tests/run_tests.sh   (UPDATE_GOLDEN=1 to refresh golden files)
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0 FAIL=0
export START_TIME=2026-01-01T00:00Z
PY=$(command -v python3 || command -v python)

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [[ -n ${2:-} ]] && printf '%s\n' "$2" | sed 's/^/       /'; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else fail "$name"; fi; }

echo "generate (sample config)"
out=$(bash "$ROOT/bin/generate.sh" --out "$TMP/build" 2>&1); rc=$?
check "exits 0" test $rc -eq 0
check "disabled job skipped" test ! -e "$TMP/build/legacy_billing"
check "manifest lists 4 jobs" test "$(wc -l <"$TMP/build/manifest.txt" | tr -d ' ')" -eq 4
check "full refresh has no watermark actions" bash -c "! grep -q get-watermark '$TMP/build/ref_countries/workflow.xml'"
check "incremental ships watermark scripts" test -x "$TMP/build/sales_orders/get_watermark.sh"
check "flume start script generated" test -x "$TMP/build/web_clicklogs/start_agent.sh"

bad_xml=""
for f in "$TMP"/build/*/*.xml; do
    "$PY" -c "import sys,xml.dom.minidom as m; m.parse(sys.argv[1])" "$f" 2>/dev/null || bad_xml+="$f "
done
if [[ -z $bad_xml ]]; then ok "all XML well-formed"; else fail "all XML well-formed" "$bad_xml"; fi

if [[ ${UPDATE_GOLDEN:-} == 1 ]]; then
    rm -rf "$ROOT/tests/golden"; mkdir -p "$ROOT/tests/golden"
    (cd "$TMP/build" && find . \( -name '*.xml' -o -name 'job.properties' -o -name 'flume.conf' \) \
        -exec cp --parents {} "$ROOT/tests/golden/" \;)
    echo "  golden files updated"
fi
golden_diff=""
while IFS= read -r g; do
    rel=${g#"$ROOT/tests/golden/"}
    d=$(diff -u --strip-trailing-cr "$g" "$TMP/build/$rel" 2>&1) || golden_diff+="$rel"$'\n'"$d"$'\n'
done < <(find "$ROOT/tests/golden" -type f)
if [[ -z $golden_diff ]]; then ok "output matches golden files"; else fail "output matches golden files" "$golden_diff"; fi

echo "validation"
out=$(bash "$ROOT/bin/generate.sh" --config "$ROOT/tests/fixtures/invalid.psv" --out "$TMP/inv" 2>&1); rc=$?
check "exits non-zero" test $rc -ne 0
for msg in "job_name 'Bad-Name' must match" "target_dir must be an absolute HDFS path" \
           "owner_email is required" "split_by is required when num_mappers > 1" \
           "file_format must be parquet, avro or text" "schedule_cron must have 5 fields" \
           "check_column is required for APPEND" "conn_alias 'no_such_db' not in connections.conf" \
           "spool_dir must be an absolute path"; do
    if grep -qF "$msg" <<<"$out"; then ok "reports: $msg"; else fail "reports: $msg" "$out"; fi
done
check "valid row still generated" test -f "$TMP/inv/good_one/workflow.xml"
check "invalid rows not generated" test ! -e "$TMP/inv/unknown_conn"
out=$(bash "$ROOT/bin/generate.sh" --config "$ROOT/tests/fixtures/bad_fields.psv" --out "$TMP/bf" 2>&1); rc=$?
if [[ $rc -ne 0 && $out == *"expected 3 fields, got 2"* ]]; then ok "wrong field count rejected"; else fail "wrong field count rejected" "$out"; fi

echo "deploy --dry-run"
out=$(bash "$ROOT/bin/deploy.sh" --build "$TMP/build" --dry-run 2>&1)
check "uploads sqoop apps" grep -q "dfs -put -f $TMP/build/sales_orders/" <<<"$out"
check "submits coordinators" test "$(grep -c -- '-run$' <<<"$out")" -eq 3
check "skips flume" grep -q "skip web_clicklogs" <<<"$out"

echo "watermark scripts (stubbed beeline/sqoop)"
app="$TMP/build/sales_orders"
export BEELINE="$ROOT/tests/stubs/beeline" SQOOP="$ROOT/tests/stubs/sqoop" STUB_LOG="$TMP/stub.log"
out=$(bash "$app/get_watermark.sh" sales_orders 2>&1)
if [[ $out == $'LAST_VALUE=100\nNEXT_VALUE=250' ]]; then ok "get_watermark emits window"; else fail "get_watermark emits window" "$out"; fi
check "set_watermark updates config" bash "$app/set_watermark.sh" sales_orders 250
check "set_watermark issued UPDATE" grep -q "SET last_value = '250' WHERE job_name = 'sales_orders'" "$STUB_LOG"
check "set_watermark rejects injection" bash -c "! bash '$app/set_watermark.sh' sales_orders \"1'; DROP TABLE x; --\""
check "get_watermark rejects bad job name" bash -c "! bash '$app/get_watermark.sh' 'x;rm'"

echo
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
