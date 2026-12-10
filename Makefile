# MeatProxyIDE — сборка, тесты и установка.
#   make build    — debug-сборка всех модулей
#   make test     — архитектурный тест + тесты Swift Testing
#   make app      — Release-сборка и упаковка build/MeatProxyIDE.app
#   make install  — make app + установка в /Applications
#   make run      — открыть установленное приложение
#   make clean    — удалить .build и build

APP_NAME      := MeatProxyIDE
BUILD_DIR     := build
APP_BUNDLE    := $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR   := /Applications
RELEASE_BIN    = $(shell swift build -c release --show-bin-path)/$(APP_NAME)

.PHONY: build test arch-check app install run clean

build:
	swift build

arch-check:
	sh scripts/check-architecture.sh

test: arch-check
	swift test

app:
	swift build -c release --product $(APP_NAME)
	rm -rf "$(APP_BUNDLE)"
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	cp "$(RELEASE_BIN)" "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"
	cp Support/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	printf 'APPL????' > "$(APP_BUNDLE)/Contents/PkgInfo"

install: app
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	ditto "$(APP_BUNDLE)" "$(INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed $(INSTALL_DIR)/$(APP_NAME).app"

run:
	open "$(INSTALL_DIR)/$(APP_NAME).app"

clean:
	rm -rf .build "$(BUILD_DIR)"
