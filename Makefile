# MeatProxyIDE — сборка, тесты и установка.
#   make build    — debug-сборка всех модулей
#   make test     — архитектурный тест, проверка локализации + тесты Swift Testing
#   make l10n-check — проверка каталогов Support/Localization/*.xcstrings и ключей в Sources
#   make app      — Release-сборка и упаковка build/MeatProxyIDE.app
#   make icon     — пересобрать Support/AppIcon.icns из Support/AppIcon.svg
#   make install  — make app + установка в /Applications
#   make dmg      — собрать build/MeatProxyIDE-<версия>.dmg из build/MeatProxyIDE.app (нужен make app)
#   make dmg-background — пересобрать Support/DMG/background*.png из background.svg
#   make notarize — make app + подпись Developer ID, нотаризация и staple .app, затем подписанный нотаризованный DMG
#   make install-notarized — make notarize + установка в /Applications
#   make staple   — повторить staple + проверку + сборку DMG для уже нотаризованной сборки
#   make dmg-preflight — проверить доступ к Finder (Automation) для раскладки DMG; DMG_SKIP_LAYOUT=1 пропускает
#   make notarize-dmg — подписать, нотаризовать и staple уже собранный DMG
#   make run      — открыть установленное приложение
#   make clean    — удалить .build и build

APP_NAME      := MeatProxyIDE
BUILD_DIR     := build
APP_BUNDLE    := $(BUILD_DIR)/$(APP_NAME).app
BUNDLE_ID     := local.meatproxyide.MeatProxyIDE
INSTALL_DIR   := /Applications
# Компилятор отвергает import модуля, не объявленного зависимостью цели в Package.swift.
SWIFT_FLAGS   := --explicit-target-dependency-import-check error
RELEASE_BIN    = $(shell swift build -c release --show-bin-path)/$(APP_NAME)
# Подпись для распространения: сертификат «Developer ID Application» из login keychain
# (первый найденный; переопределить: make notarize DEVELOPER_ID="Developer ID Application: …").
DEVELOPER_ID  ?= $(shell security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -n 1)
# Нотаризация — ключом App Store Connect API (команды Team): файл с ASC_KEY_PATH, ASC_KEY_ID,
# ASC_ISSUER_ID. Профиль notarytool в Keychain не годится: из песочницы агента его не видно.
ASC_ENV_FILE  ?= $(HOME)/.config/apple-developer/asc.env
VERSION        = $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist)
NOTARY_ZIP    := $(BUILD_DIR)/$(APP_NAME)-notary.zip
DIST_DMG       = $(BUILD_DIR)/$(APP_NAME)-$(VERSION).dmg

.PHONY: build test arch-check l10n-check app icon install install-notarized notarize notarize-dmg staple dmg dmg-preflight dmg-background sign-release copy-to-applications run clean

build: arch-check
	swift build $(SWIFT_FLAGS)

arch-check:
	sh scripts/check-architecture.sh

l10n-check:
	sh scripts/check-localization.sh

test: arch-check l10n-check
	swift test $(SWIFT_FLAGS)

app: arch-check l10n-check
	swift build -c release --product $(APP_NAME) $(SWIFT_FLAGS)
	rm -rf "$(APP_BUNDLE)"
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	cp "$(RELEASE_BIN)" "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"
	cp Support/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	cp Support/AppIcon.icns "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns"
	cp LICENSE THIRD-PARTY-NOTICES.md "$(APP_BUNDLE)/Contents/Resources/"
	# Движок схем предпросмотра Markdown (Support/Mermaid/README.md).
	cp Support/Mermaid/mermaid.min.js "$(APP_BUNDLE)/Contents/Resources/"
	# Каталоги строк → <язык>.lproj/<таблица>.strings (и .stringsdict для plural) в Resources бандла.
	for catalog in Support/Localization/*.xcstrings; do \
		[ -e "$$catalog" ] || continue; \
		xcrun xcstringstool compile "$$catalog" --output-directory "$(APP_BUNDLE)/Contents/Resources" || exit 1; \
	done
	printf 'APPL????' > "$(APP_BUNDLE)/Contents/PkgInfo"
	# Ad-hoc подпись бандла (без сертификата): запечатывает Info.plist, codesign --verify проходит.
	codesign --force --sign - "$(APP_BUNDLE)"

# Иконка: исходник Support/AppIcon.svg, результат Support/AppIcon.icns коммитится.
icon:
	sh scripts/make-icon.sh

# Developer ID + hardened runtime + secure timestamp (нужна сеть) — требования нотаризации.
sign-release: app
	@test -n "$(DEVELOPER_ID)" || { echo "No 'Developer ID Application' identity in keychain"; exit 1; }
	codesign --force --options runtime --timestamp --sign "$(DEVELOPER_ID)" "$(APP_BUNDLE)"
	codesign --verify --strict --deep --verbose=2 "$(APP_BUNDLE)"

# Фон DMG: исходник Support/DMG/background.svg, PNG коммитятся.
dmg-background:
	sh scripts/make-dmg-background.sh

# Ранняя проверка до подписи и нотаризации: раскладка окна пишется через Finder.
dmg-preflight:
	sh scripts/make-dmg.sh --preflight

# DMG: из build/MeatProxyIDE.app (make app). Фон и раскладка — Support/DMG, scripts/make-dmg.sh.
dmg: dmg-preflight
	sh scripts/make-dmg.sh "$(APP_BUNDLE)" "$(DIST_DMG)" "$(APP_NAME)"

notarize: dmg-preflight sign-release
	rm -f "$(NOTARY_ZIP)" "$(DIST_DMG)"
	ditto -c -k --keepParent "$(APP_BUNDLE)" "$(NOTARY_ZIP)"
	@test -r "$(ASC_ENV_FILE)" || { echo "No App Store Connect API key config: $(ASC_ENV_FILE)"; exit 2; }
	. "$(ASC_ENV_FILE)" && xcrun notarytool submit "$(NOTARY_ZIP)" \
		--key "$$ASC_KEY_PATH" --key-id "$$ASC_KEY_ID" --issuer "$$ASC_ISSUER_ID" --wait
	$(MAKE) staple

# Тикет нотаризации раздаётся через CloudKit; сразу после Accepted запрос часто обрывается
# (Error 68, «network connection was lost») — повторяем с паузой.
staple:
	@for i in 1 2 3 4 5 6; do \
		xcrun stapler staple "$(APP_BUNDLE)" && xcrun stapler validate "$(APP_BUNDLE)" && exit 0; \
		echo "stapler failed (attempt $$i/6), retrying in 15 s..."; sleep 15; \
	done; exit 68
	spctl --assess --type execute --verbose=2 "$(APP_BUNDLE)"
	rm -f "$(NOTARY_ZIP)"
	$(MAKE) dmg
	$(MAKE) notarize-dmg
	@echo "Notarized: $(APP_BUNDLE), $(DIST_DMG)"

# Подпись DMG Developer ID, нотаризация ключом ASC, staple и проверка Gatekeeper для DMG.
notarize-dmg:
	@test -n "$(DEVELOPER_ID)" || { echo "No 'Developer ID Application' identity in keychain"; exit 1; }
	@test -r "$(ASC_ENV_FILE)" || { echo "No App Store Connect API key config: $(ASC_ENV_FILE)"; exit 2; }
	codesign --force --timestamp --sign "$(DEVELOPER_ID)" "$(DIST_DMG)"
	codesign --verify --verbose=2 "$(DIST_DMG)"
	. "$(ASC_ENV_FILE)" && xcrun notarytool submit "$(DIST_DMG)" \
		--key "$$ASC_KEY_PATH" --key-id "$$ASC_KEY_ID" --issuer "$$ASC_ISSUER_ID" --wait
	@for i in 1 2 3 4 5 6; do \
		xcrun stapler staple "$(DIST_DMG)" && xcrun stapler validate "$(DIST_DMG)" && exit 0; \
		echo "stapler failed (attempt $$i/6), retrying in 15 s..."; sleep 15; \
	done; exit 68
	spctl -a -t open --context context:primary-signature -v "$(DIST_DMG)"

install: app
	$(MAKE) copy-to-applications

install-notarized: notarize
	$(MAKE) copy-to-applications

copy-to-applications:
	@if pgrep -x $(APP_NAME) >/dev/null; then \
		echo "Quitting running $(APP_NAME)..."; \
		osascript -e 'tell application id "$(BUNDLE_ID)" to quit' || true; \
		for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x $(APP_NAME) >/dev/null || break; sleep 0.5; done; \
	fi
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	ditto "$(APP_BUNDLE)" "$(INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed $(INSTALL_DIR)/$(APP_NAME).app"

run:
	open "$(INSTALL_DIR)/$(APP_NAME).app"

clean:
	rm -rf .build "$(BUILD_DIR)"
