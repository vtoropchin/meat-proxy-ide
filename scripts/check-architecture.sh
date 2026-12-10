#!/bin/sh
# Архитектурный тест: Dependency Rule по импортам.
#   Core — ни AppKit/SwiftUI/Cocoa/UIKit, ни внешних модулей проекта (Git, UI).
#   Git  — без AppKit/SwiftUI/Cocoa и без UI.
#   UI   — без Git (адаптеры подключает только Main).
# Граф целей в Package.swift это тоже запрещает компилятором; скрипт ловит
# импорт системных UI-фреймворков, которых граф не видит.
set -eu
cd "$(dirname "$0")/.."

fail=0
check() {
    dir=$1; pattern=$2; why=$3
    [ -d "$dir" ] || { echo "Architecture check: missing source directory $dir"; exit 1; }
    hits=$(grep -rnE --include='*.swift' "^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+(class |struct |enum |protocol |func |var |let |typealias )?($pattern)([.[:space:]]|$)" "$dir" || true)
    if [ -n "$hits" ]; then
        echo "Dependency Rule violation ($why):"
        echo "$hits"
        fail=1
    fi
}

check Sources/Core 'AppKit|SwiftUI|Cocoa|UIKit|Combine|Git|UI' 'Core imports a framework or outer module'
check Sources/Git  'AppKit|SwiftUI|Cocoa|UIKit|UI' 'Git imports UI'
check Sources/UI   'Git' 'UI imports the Git adapter'

if [ "$fail" -ne 0 ]; then
    exit 1
fi
echo "Architecture check passed: dependencies point inward."
