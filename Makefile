# MeatProxyIDE — сборка, тесты и установка.
#   make build    — debug-сборка всех модулей
#   make test     — архитектурный тест + тесты Swift Testing
#   make app      — Release-сборка и упаковка build/MeatProxyIDE.app
#   make icon     — пересобрать Support/AppIcon.icns из Support/AppIcon.svg
#   make install  — make app + установка в /Applications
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

.PHONY: build test arch-check app icon install run clean

build: arch-check
	swift build $(SWIFT_FLAGS)

arch-check:
	sh scripts/check-architecture.sh

test: arch-check
	swift test $(SWIFT_FLAGS)

app: arch-check
	swift build -c release --product $(APP_NAME) $(SWIFT_FLAGS)
	rm -rf "$(APP_BUNDLE)"
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	cp "$(RELEASE_BIN)" "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"
	cp Support/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	cp Support/AppIcon.icns "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns"
	printf 'APPL????' > "$(APP_BUNDLE)/Contents/PkgInfo"
	# Ad-hoc подпись бандла (без сертификата): запечатывает Info.plist, codesign --verify проходит.
	codesign --force --sign - "$(APP_BUNDLE)"

# Иконка: исходник Support/AppIcon.svg, результат Support/AppIcon.icns коммитится.
icon:
	sh scripts/make-icon.sh

install: app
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
