#!/bin/sh
# Архитектурный тест: Dependency Rule по импортам.
#   Core — ни AppKit/SwiftUI/Cocoa/UIKit, ни внешних модулей проекта (Git, UI).
#   Git  — без AppKit/SwiftUI/Cocoa и без UI.
#   UI   — без Git, Hosting и FileSystem (адаптеры подключает только Main).
#   Hosting — без UI-фреймворков, UI и Git.
#   FileSystem — без AppKit/SwiftUI/Cocoa, без UI и Git.
#   SymbolStore — без AppKit/SwiftUI/Cocoa и других адаптеров; SQLite3 не выходит за его пределы.
#   Diagrams — без SwiftUI и других адаптеров; WebKit не выходит за его пределы.
#   Syntax — без AppKit/SwiftUI/Cocoa и других адаптеров; tree-sitter не выходит за его пределы.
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

check Sources/Core 'AppKit|SwiftUI|Cocoa|UIKit|Combine|Git|Hosting|UI|FileSystem' 'Core imports a framework or outer module'
check Sources/Git  'AppKit|SwiftUI|Cocoa|UIKit|UI' 'Git imports UI'
check Sources/UI   'Git' 'UI imports the Git adapter'
check Sources/Hosting 'AppKit|SwiftUI|Cocoa|UIKit|Git|UI' 'Hosting imports UI or another adapter'
check Sources/UI   'Hosting' 'UI imports the Hosting adapter'
check Sources/FileSystem 'AppKit|SwiftUI|Cocoa|UIKit|Git|UI' 'FileSystem imports UI or another adapter'
check Sources/UI   'FileSystem' 'UI imports the FileSystem adapter'
check Sources/Syntax 'AppKit|SwiftUI|Cocoa|UIKit|Git|UI|Hosting|FileSystem' 'Syntax imports UI or another adapter'
check Sources/SymbolStore 'AppKit|SwiftUI|Cocoa|UIKit|Git|UI|Hosting|FileSystem|Syntax|SwiftTreeSitter|TreeSitter[A-Za-z]*' 'SymbolStore imports UI or another adapter'
check Sources/Git 'SymbolStore|SQLite3' 'Git imports the SymbolStore adapter or SQLite'
check Sources/Hosting 'SymbolStore|SQLite3' 'Hosting imports the SymbolStore adapter or SQLite'
check Sources/FileSystem 'SymbolStore|SQLite3' 'FileSystem imports the SymbolStore adapter or SQLite'
check Sources/Core 'SymbolStore|SQLite3' 'Core imports the SymbolStore adapter or SQLite'
check Sources/UI   'SymbolStore|SQLite3' 'UI imports the SymbolStore adapter or SQLite'
check Sources/Syntax 'SymbolStore|SQLite3' 'Syntax imports the SymbolStore adapter or SQLite'
check Sources/Core 'Syntax|SwiftTreeSitter|TreeSitter[A-Za-z]*' 'Core imports the Syntax adapter or tree-sitter'
check Sources/UI   'Syntax|SwiftTreeSitter|TreeSitter[A-Za-z]*' 'UI imports the Syntax adapter or tree-sitter'
check Sources/Core 'Diagrams|WebKit' 'Core imports the Diagrams adapter or WebKit'
check Sources/UI   'Diagrams|WebKit' 'UI imports the Diagrams adapter or WebKit'
check Sources/Diagrams 'SwiftUI|Git|UI|Hosting|FileSystem|Syntax|SymbolStore|SQLite3|SwiftTreeSitter|TreeSitter[A-Za-z]*' 'Diagrams imports UI or another adapter'
for dir in Sources/Git Sources/Hosting Sources/FileSystem Sources/Syntax Sources/SymbolStore; do
    check "$dir" 'Diagrams|WebKit' 'adapter imports the Diagrams adapter or WebKit'
done

# Тема: в UI цвета берутся только из дизайн-токенов (NSColor.theme / Color.theme).
# Литералы и системные цвета допустимы лишь в Sources/UI/Theme, который переводит палитру темы в цвета платформы.
color_literal='(^|[^A-Za-z])(NS|UI|CG)?Color(\.init)?\((red|srgbRed|calibratedRed|deviceRed|displayP3Red|white|calibratedWhite|deviceWhite|genericWhite|hue|calibratedHue|deviceHue|cgColor|nsColor|named|\.sRGB|\.displayP3|")|#colorLiteral|NSColor\.[a-z][A-Za-z]*Color([^A-Za-z]|$)|NSColor\.(system[A-Z][A-Za-z]*|clear|black|white|red|green|blue|gray|darkGray|lightGray|orange|yellow|purple|brown|cyan|magenta)([^A-Za-z]|$)|Color\.(red|green|blue|gray|orange|yellow|purple|pink|brown|cyan|mint|teal|indigo|black|white|primary|secondary|accentColor)([^A-Za-z]|$)|(foregroundStyle|foregroundColor|backgroundStyle|background|fill|stroke|strokeBorder|border|tint|shadow|listRowBackground|accentColor)\( *\.(red|green|blue|gray|orange|yellow|purple|pink|brown|cyan|mint|teal|indigo|black|white|primary|secondary|accentColor)([^A-Za-z(]|$)|\.system(Red|Green|Blue|Gray|Orange|Yellow|Purple|Pink|Brown|Teal|Indigo|Mint|Cyan)([^A-Za-z]|$)'
# grep: 0 — найдено, 1 — нет совпадений, иначе ошибка (например, сломанный regex) — тоже провал.
status=0
color_hits=$(grep -rnE --include='*.swift' "$color_literal" Sources/UI) || status=$?
if [ "$status" -gt 1 ]; then
    echo "Theme rule check failed: grep exit $status"
    exit 1
fi
color_hits=$(printf '%s\n' "$color_hits" | grep -v '^Sources/UI/Theme/' | grep -v '^$' || true)
if [ -n "$color_hits" ]; then
    echo "Theme rule violation (UI colors must come from design tokens):"
    echo "$color_hits"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    exit 1
fi
echo "Architecture check passed: dependencies point inward."
