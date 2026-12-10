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

# Тема: в UI цвета берутся только из дизайн-токенов (NSColor.theme / Color.theme).
# Литералы и системные цвета допустимы лишь в Sources/UI/Theme, который переводит палитру Core.
color_literal='(NS|UI|CG)?Color\((red|srgbRed|calibratedRed|deviceRed|displayP3Red|white|calibratedWhite|deviceWhite|genericWhite|hue|calibratedHue|deviceHue|cgColor|nsColor|\.sRGB|\.displayP3)|#colorLiteral|NSColor\.[a-z][A-Za-z]*Color([^A-Za-z]|$)|NSColor\.(system[A-Z][A-Za-z]*|black|white|red|green|blue|gray|darkGray|lightGray|orange|yellow|purple|brown|cyan|magenta)([^A-Za-z]|$)|Color\.(red|green|blue|gray|orange|yellow|purple|pink|brown|cyan|mint|teal|indigo|black|white|primary|secondary|accentColor)([^A-Za-z]|$)|[(:,] *\.(red|green|blue|gray|orange|yellow|purple|pink|brown|cyan|mint|teal|indigo|white|accentColor)([^A-Za-z(]|$)|\.system(Red|Green|Blue|Gray|Orange|Yellow|Purple|Pink|Brown|Teal|Indigo|Mint|Cyan)([^A-Za-z]|$)'
color_hits=$(grep -rnE --include='*.swift' "$color_literal" Sources/UI | grep -v '^Sources/UI/Theme/' || true)
if [ -n "$color_hits" ]; then
    echo "Theme rule violation (UI colors must come from design tokens):"
    echo "$color_hits"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    exit 1
fi
echo "Architecture check passed: dependencies point inward."
