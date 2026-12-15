#!/bin/sh
# Повторяемый замер бюджета ресурсов MeatProxyIDE (методика — docs/budget.md).
#
#   scripts/measure-budget.sh [--repo PATH] [--runs N] [--skip-build] [--settle S] [--hold S]
#                             [--trace] [--out DIR]
#
# Release-сборка (make app) копируется во временный бандл с отдельным bundle id
# (local.meatproxyide.budget-smoke): замер не трогает настройки и недавние проекты
# пользователя. Каждый запуск стартует с чистым доменом настроек и восстановленным проектом,
# приложение само проходит сценарий BudgetSmoke (окно → 5 файлов → дифф → лог и терминал),
# печатает замеры и завершается. Без взаимодействия с UI.
#
# Репозиторий по умолчанию — синтетический (50 000 файлов, 30 000 коммитов, ветки и merge;
# scripts/budget/make-synthetic-repo.py) во временной папке вне проекта; --repo PATH — любой
# свой репозиторий (5 крупнейших отслеживаемых файлов исходников откроются в редакторе).
#
# Бюджет: холодный старт до интерактивного окна < 1000 мс (медиана запусков; первый запуск после
# сборки — отдельно), память (phys_footprint) < 150 МБ после сценария и выдержки; RSS и пик —
# справочно. Выход 1 — бюджет превышен.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${MEATPROXY_BUDGET_WORK:-${TMPDIR:-/tmp}/meatproxyide-budget}
REPO=""
RUNS=5
BUILD=1
SETTLE=15
HOLD=6
TRACE=0
OUT=""
START_BUDGET_MS=1000
MEMORY_BUDGET_MB=150
BUNDLE_ID=local.meatproxyide.budget-smoke

while [ $# -gt 0 ]; do
    case "$1" in
        --repo) REPO=$2; shift 2 ;;
        --runs) RUNS=$2; shift 2 ;;
        --skip-build) BUILD=0; shift ;;
        --settle) SETTLE=$2; shift 2 ;;
        --hold) HOLD=$2; shift 2 ;;
        --trace) TRACE=1; shift ;;
        --out) OUT=$2; shift 2 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

mkdir -p "$WORK"
OUT=${OUT:-$WORK/report-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$OUT"

# 1. Сборка и бандл замера.
if [ "$BUILD" = 1 ]; then
    (cd "$ROOT" && make app >/dev/null)
fi
SOURCE_APP="$ROOT/build/MeatProxyIDE.app"
[ -d "$SOURCE_APP" ] || { echo "no $SOURCE_APP: run make app" >&2; exit 2; }
APP="$WORK/MeatProxyIDE-budget.app"
rm -rf "$APP"
ditto "$SOURCE_APP" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
BINARY="$APP/Contents/MacOS/MeatProxyIDE"

# 2. Репозиторий и файлы сценария.
if [ -z "$REPO" ]; then
    REPO="$WORK/synthetic-50k"
    # Описание сценария лежит в .git репозитория: его наличие — признак готового генератора.
    if [ ! -f "$REPO/.git/budget-repo.json" ]; then
        rm -rf "$REPO"
        echo "Generating synthetic repository in $REPO…" >&2
        python3 -I "$ROOT/scripts/budget/make-synthetic-repo.py" "$REPO" > "$WORK/synthetic.json"
        cp "$WORK/synthetic.json" "$REPO/.git/budget-repo.json"
    fi
fi
PROJECT=$(git -C "$REPO" rev-parse --show-toplevel)
if [ -f "$PROJECT/.git/budget-repo.json" ]; then
    FILES=$(python3 -I -c 'import json,sys; print(":".join(json.load(open(sys.argv[1]))["open_files"]))' \
        "$PROJECT/.git/budget-repo.json")
    DIFF=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["diff_file"])' \
        "$PROJECT/.git/budget-repo.json")
else
    # Свой репозиторий: 5 крупнейших отслеживаемых текстовых исходников; дифф — первый из них.
    FILES=$(git -C "$PROJECT" ls-files -z -- '*.swift' '*.ts' '*.js' '*.py' '*.go' '*.rs' '*.c' '*.h' '*.md' \
        | xargs -0 -I{} sh -c 'printf "%s\t%s\n" "$(wc -c < "$1" 2>/dev/null || echo 0)" "$1"' _ "$PROJECT/{}" \
        | sort -rn | awk -F'\t' '$1 < 400000 {print $2}' | head -5 | sed "s|^$PROJECT/||" | paste -sd: -)
    DIFF=${FILES%%:*}
fi
FILE_COUNT=$(git -C "$PROJECT" ls-files | wc -l | tr -d ' ')
COMMIT_COUNT=$(git -C "$PROJECT" rev-list --all --count)

now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }

run_once() { # $1 — номер запуска, $2 — пауза перед выходом
    defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
    defaults write "$BUNDLE_ID" workspace.openProjects -array "$PROJECT"
    # Индекс символов каждого запуска строится заново (холодный худший случай); MEATPROXY_BUDGET_WARM=1 — с прошлым.
    [ "${MEATPROXY_BUDGET_WARM:-0}" = 1 ] || rm -rf "$HOME/Library/Caches/$BUNDLE_ID/SymbolIndex"
    LOG="$OUT/run$1.log"
    : > "$LOG"
    # Запуск через LaunchServices (open), как из Dock/Finder: так действует LSEnvironment
    # из Info.plist (MallocLargeCache=0). -W ждёт выхода, -n — новый экземпляр.
    LAUNCH_MS=$(now_ms)
    echo "$LAUNCH_MS" > "$OUT/run$1.launch_ms"
    open -n -W --stdout "$LOG" --stderr "$OUT/run$1.stderr" \
        --env MEATPROXY_SMOKE_PROJECT="$PROJECT" --env MEATPROXY_SMOKE_FILES="$FILES" \
        --env MEATPROXY_SMOKE_DIFF="$DIFF" --env MEATPROXY_SMOKE_SETTLE="$SETTLE" --env MallocLargeCache=0 \
        --env MEATPROXY_SMOKE_HOLD="$2" "$APP" &
    OPEN_PID=$!
    if [ "$2" != 0 ]; then
        # Внешние замеры во время паузы: дождаться первого отчёта (после выдержки).
        while kill -0 "$OPEN_PID" 2>/dev/null && ! grep -q BUDGET_SMOKE "$LOG"; do sleep 0.5; done
        PID=$(grep BUDGET_SMOKE "$LOG" | head -1 | sed 's/^BUDGET_SMOKE //' \
            | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["pid"])' 2>/dev/null || true)
        if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
            ps -o rss=,vsz= -p "$PID" > "$OUT/ps.txt" || true
            footprint -p "$PID" > "$OUT/footprint.txt" 2>&1 || true
            vmmap -summary "$PID" > "$OUT/vmmap.txt" 2>&1 || true
            leaks "$PID" > "$OUT/leaks.txt" 2>&1 || true
        fi
    fi
    wait "$OPEN_PID" || { echo "run $1: app exited with error (see $OUT/run$1.stderr)" >&2; return 1; }
    grep BUDGET_SMOKE "$LOG" | tail -1 | sed 's/^BUDGET_SMOKE //' > "$OUT/run$1.json"
    [ -s "$OUT/run$1.json" ] || { echo "run $1: no BUDGET_SMOKE report" >&2; return 1; }
}

LOAD_BEFORE=$(sysctl -n vm.loadavg | tr -d '{}')
i=1
while [ "$i" -le "$RUNS" ]; do
    if [ "$i" = "$RUNS" ]; then run_once "$i" "$HOLD"; else run_once "$i" 0; fi
    i=$((i + 1))
done
LOAD_AFTER=$(sysctl -n vm.loadavg | tr -d '{}')

if [ "$TRACE" = 1 ] && command -v xctrace >/dev/null; then
    defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
    defaults write "$BUNDLE_ID" workspace.openProjects -array "$PROJECT"
    xctrace record --template Leaks --output "$OUT/leaks.trace" --time-limit 60s \
        --env MEATPROXY_SMOKE_PROJECT="$PROJECT" --env MEATPROXY_SMOKE_FILES="$FILES" \
        --env MEATPROXY_SMOKE_DIFF="$DIFF" --env MEATPROXY_SMOKE_SETTLE="$SETTLE" --env MallocLargeCache=0 \
        --launch -- "$BINARY" > "$OUT/xctrace.log" 2>&1 || echo "xctrace failed, see $OUT/xctrace.log" >&2
fi
defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true

# 3. Сводка и проверка бюджета.
python3 -I - "$OUT" "$RUNS" "$START_BUDGET_MS" "$MEMORY_BUDGET_MB" "$PROJECT" "$FILE_COUNT" "$COMMIT_COUNT" \
    "$LOAD_BEFORE" "$LOAD_AFTER" <<'PY'
import json, os, re, statistics, sys
out, runs, start_budget, rss_budget = sys.argv[1], int(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
project, files, commits, load_before, load_after = sys.argv[5:10]
reports = [json.load(open(os.path.join(out, f"run{i}.json"))) for i in range(1, runs + 1)]
interactive = [r["timings_ms"]["interactive"] for r in reports]
launch = [r["timings_ms"]["didFinishLaunching"] for r in reports]
# Время от запроса запуска (open) до интерактивного окна: включает LaunchServices.
requested = [int(open(os.path.join(out, f"run{i}.launch_ms")).read()) for i in range(1, runs + 1)]
from_open = [r["interactive_unix_ms"] - t for r, t in zip(reports, requested)]
malloc_cache = sorted({str(r.get("malloc_large_cache")) for r in reports})
settled = [r["memory_mb"]["settled"]["rss"] for r in reports]
settled_fp = [r["memory_mb"]["settled"]["footprint"] for r in reports]
peak = [r["peak_mb"]["rss"] for r in reports]
peak_fp = [r["peak_mb"]["footprint"] for r in reports]
index_ms = [r["timings_ms"]["indexFinished"] - r["timings_ms"]["interactive"] for r in reports
            if "indexFinished" in r["timings_ms"]]
index_states = sorted({r.get("symbol_index", {}).get("state", "none") for r in reports})
database_mb = max((r.get("symbol_index", {}).get("database_bytes", 0) for r in reports), default=0) / 1048576
held = reports[-1]["memory_mb"].get("held", {})

def leaks_summary():
    path = os.path.join(out, "leaks.txt")
    if not os.path.exists(path):
        return None
    match = re.search(r"(\d+) leaks? for (\d+) total leaked bytes", open(path, errors="replace").read())
    return {"leaks": int(match.group(1)), "bytes": int(match.group(2))} if match else {"leaks": None}

summary = {
    "project": project, "files": int(files), "commits": int(commits),
    "load_before": load_before.strip(), "load_after": load_after.strip(), "runs": runs,
    "interactive_ms": {"first": interactive[0], "median": statistics.median(interactive), "max": max(interactive),
                       "all": interactive},
    "did_finish_launching_ms": {"median": statistics.median(launch)},
    "open_to_interactive_ms": {"median": statistics.median(from_open), "max": max(from_open), "all": from_open},
    "malloc_large_cache": malloc_cache,
    "rss_mb": {"settled_max": max(settled), "peak_max": max(peak), "held": held.get("rss")},
    "footprint_mb": {"settled_max": max(settled_fp), "peak_max": max(peak_fp), "held": held.get("footprint")},
    "leaks": leaks_summary(),
    "symbol_index": {"states": index_states, "first_index_s": [round(v / 1000, 1) for v in index_ms],
                     "database_mb": round(database_mb, 1)},
    "budget": {"interactive_ms": start_budget, "footprint_mb": rss_budget},
}
ok_start = summary["interactive_ms"]["median"] < start_budget
# Гейт памяти — phys_footprint (собственная память процесса); RSS включает общий dyld-кэш
# системных фреймворков (~400 МБ) и приводится справочно (docs/budget.md).
ok_mem = summary["footprint_mb"]["settled_max"] < rss_budget
ok_cache = malloc_cache == ["0"]
summary["pass"] = {"start": ok_start, "memory": ok_mem, "lsenvironment": ok_cache}
json.dump(summary, open(os.path.join(out, "summary.json"), "w"), indent=2, sort_keys=True)

def verdict(ok): return "PASS" if ok else "FAIL"
print(f"Repository: {project} ({files} files, {commits} commits); load avg {load_before} → {load_after}")
print(f"Start to interactive window: median {summary['interactive_ms']['median']:.0f} ms, "
      f"first {interactive[0]:.0f} ms, max {max(interactive):.0f} ms (budget < {start_budget:.0f}) — {verdict(ok_start)}")
print(f"open → interactive: median {statistics.median(from_open):.0f} ms, max {max(from_open):.0f} ms")
print(f"Footprint after scenario: max {max(settled_fp):.1f} MB (budget < {rss_budget:.0f}) — {verdict(ok_mem)}; "
      f"peak {max(peak_fp):.1f} MB")
print(f"RSS (shared system pages included, informational): settled max {max(settled):.1f} MB, peak {max(peak):.1f} MB")
print(f"MallocLargeCache from LSEnvironment: {malloc_cache} — {verdict(ok_cache)}")
print(f"Symbol index: {index_states}, indexing after interactive window: "
      f"{[round(v / 1000, 1) for v in index_ms]} s, database {database_mb:.1f} MB")
if summary["leaks"] is not None:
    print(f"leaks: {summary['leaks']}")
print(f"Report: {out}")
sys.exit(0 if ok_start and ok_mem and ok_cache else 1)
PY
