SWIFT       ?= swift
SWIFTLINT   ?= swiftlint
SWIFTFORMAT ?= swiftformat
CODESIGN    ?= codesign
LSREGISTER  ?= /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

ifeq ($(shell xcode-select -p 2>/dev/null),/Library/Developer/CommandLineTools)
ifneq ($(wildcard /Applications/Xcode.app/Contents/Developer/usr/bin/actool),)
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
endif
endif

PRODUCT    := mailbell
APP_NAME   := Mailbell
BUNDLE_ID  := com.samzong.mailbell
BUILD_DIR  := .build
APP_BUNDLE := /Applications/$(APP_NAME).app
INFO_PLIST := Resources/Info.plist
VERSION    := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $(INFO_PLIST))
APP_ICON   := Resources/AppIcon.icns
ASSETS     := Resources/Assets.xcassets
ARCH       ?= arm64

DMG_DIR     := $(BUILD_DIR)/dmg
DMG_STAGING := $(DMG_DIR)/staging
DMG_PATH    := $(BUILD_DIR)/$(APP_NAME)-$(VERSION)-$(ARCH).dmg
DMG_BACKGROUND := Resources/dmg/background.tiff
DMG_LAYOUT     := Resources/dmg/DS_Store

# Signing identity: shell CODE_SIGN_IDENTITY wins, else .env CODE_SIGN_IDENTITY,
# else ad-hoc ("-"). Handled safely inside Scripts/codesign_app.sh without shell
# interpolation of .env contents.
CODE_SIGN_IDENTITY ?=
export CODE_SIGN_IDENTITY
export CODESIGN

BOLD  := \033[1m
CYAN  := \033[36m
GREEN := \033[32m
RESET := \033[0m

.DEFAULT_GOAL := help

# -- Development --------------------------------------------------------------

.PHONY: build app run test lint format format-check check

build: ## Build debug artifacts
	$(SWIFT) build -c debug

app: ## Build the debug executable product
	$(SWIFT) build -c debug --product $(PRODUCT)

run: app ## Run the debug executable (unbundled; notifications need 'make install')
	$(BUILD_DIR)/debug/$(PRODUCT)

test: ## Run tests
	$(SWIFT) test

lint: ## Run SwiftLint
	$(SWIFTLINT) lint --strict --quiet Sources Tests

format: ## Format sources
	$(SWIFTFORMAT) Sources Tests

format-check: ## Check Swift formatting without writing files
	$(SWIFTFORMAT) Sources Tests --lint

check: build format-check lint test ## Build, check formatting, lint, and run tests
	@printf '\n$(GREEN)[ok] All checks passed$(RESET)\n\n'

# -- Packaging ----------------------------------------------------------------

.PHONY: icons dmg dmg-layout install uninstall refresh-icons remove-install-staging

icons: ## Regenerate AppIcon PNGs and AppIcon.icns from Resources/logo.png and logo-small.png
	@chmod +x Scripts/generate_app_icon.sh
	Scripts/generate_app_icon.sh

define compile-app-resources
	xcrun actool --compile $(1)/Contents/Resources \
		--platform macosx \
		--minimum-deployment-target 13.0 \
		--app-icon AppIcon \
		--output-partial-info-plist /dev/null \
		$(ASSETS) >/dev/null
endef

refresh-icons: install ## Reinstall and flush macOS icon caches for Mailbell
	rm -rf $(HOME)/Library/Caches/com.apple.iconservices.store
	-$(LSREGISTER) -kill -r -domain local -domain system -domain user >/dev/null 2>&1
	-$(LSREGISTER) -f "$(APP_BUNDLE)" >/dev/null 2>&1
	touch "$(APP_BUNDLE)"
	-killall Finder >/dev/null 2>&1
	@printf "Icon cache refreshed for %s\n" "$(APP_BUNDLE)"

dmg-layout: ## Regenerate the DMG window layout (needs: pip install ds-store==1.3.4 mac-alias==2.2.4)
	python3 Scripts/generate_dmg_layout.py

dmg: icons ## Build an ad-hoc signed DMG
	$(SWIFT) build -c release --arch $(ARCH) --product $(PRODUCT)
	rm -rf $(DMG_STAGING)
	mkdir -p $(DMG_STAGING)/$(APP_NAME).app/Contents/MacOS
	mkdir -p $(DMG_STAGING)/$(APP_NAME).app/Contents/Resources
	cp $$($(SWIFT) build -c release --arch $(ARCH) --product $(PRODUCT) --show-bin-path)/$(PRODUCT) $(DMG_STAGING)/$(APP_NAME).app/Contents/MacOS/$(APP_NAME)
	cp $(INFO_PLIST) $(DMG_STAGING)/$(APP_NAME).app/Contents/Info.plist
	Scripts/inject_oauth_config.sh $(DMG_STAGING)/$(APP_NAME).app/Contents/Info.plist
	$(call compile-app-resources,$(DMG_STAGING)/$(APP_NAME).app)
	Scripts/codesign_app.sh $(DMG_STAGING)/$(APP_NAME).app
	ln -s /Applications $(DMG_STAGING)/Applications
	mkdir -p $(DMG_STAGING)/.background
	cp $(DMG_BACKGROUND) $(DMG_STAGING)/.background/background.tiff
	cp $(DMG_LAYOUT) $(DMG_STAGING)/.DS_Store
	rm -f $(DMG_PATH)
	hdiutil create -volname "$(APP_NAME)" \
		-srcfolder $(DMG_STAGING) \
		-fs HFS+ \
		-ov -format UDZO \
		$(DMG_PATH)
	rm -rf $(DMG_DIR)
	@printf "DMG created: %s\n" "$(DMG_PATH)"

# A staging folder carries the ID of the install process that owns it. It is kept while a
# process with that ID is running, and removed otherwise.
remove-install-staging:
	@set -eu; \
	for old in "$$(dirname "$(APP_BUNDLE)")"/.mailbell-install.*; do \
		pid=$${old##*/.mailbell-install.}; \
		pid=$${pid%%.*}; \
		case "$$pid" in \
			''|*[!0-9]*) ;; \
			*) if kill -0 "$$pid" 2>/dev/null; then continue; fi ;; \
		esac; \
		rm -rf "$$old"; \
	done

install: remove-install-staging icons ## Install an ad-hoc signed app bundle to /Applications
	$(SWIFT) build -c release --arch $(ARCH) --product $(PRODUCT)
	@set -eu; \
	stage=$$(mktemp -d "$$(dirname "$(APP_BUNDLE)")/.mailbell-install.$$$$.XXXXXX"); \
	trap 'rm -rf "$$stage"' EXIT; \
	trap 'exit 1' HUP INT TERM; \
	app="$$stage/$(APP_NAME).app"; \
	mkdir -p "$$app/Contents/MacOS" "$$app/Contents/Resources"; \
	cp "$(INFO_PLIST)" "$$app/Contents/Info.plist"; \
	Scripts/inject_oauth_config.sh "$$app/Contents/Info.plist"; \
	bin=$$($(SWIFT) build -c release --arch $(ARCH) --product $(PRODUCT) --show-bin-path); \
	cp "$$bin/$(PRODUCT)" "$$app/Contents/MacOS/$(APP_NAME)"; \
	$(call compile-app-resources,"$$app"); \
	if [ ! -s "$$app/Contents/Resources/AppIcon.icns" ] || [ ! -s "$$app/Contents/Resources/Assets.car" ]; then \
		echo "error: actool did not generate the app icon and asset catalog" >&2; \
		exit 1; \
	fi; \
	Scripts/codesign_app.sh "$$app"; \
	$(SWIFT) Scripts/InstallApp.swift "$$app" "$(APP_BUNDLE)"
	-$(LSREGISTER) -f "$(APP_BUNDLE)" >/dev/null 2>&1
	@printf "Installed to %s\n" "$(APP_BUNDLE)"

uninstall: ## Remove the installed app bundle
	rm -rf "$(APP_BUNDLE)"
	@$(MAKE) --no-print-directory remove-install-staging
	@printf "Removed %s\n" "$(APP_BUNDLE)"

# -- Maintenance --------------------------------------------------------------

.PHONY: clean

clean: ## Remove SwiftPM build artifacts
	$(SWIFT) package clean
	rm -rf $(BUILD_DIR)

# -- Help ---------------------------------------------------------------------

.PHONY: help

help: ## Show available targets
	@awk 'BEGIN {FS = ":.*## "; printf "\n$(BOLD)mailbell$(RESET) - macOS menu bar Gmail notifier\n"} \
		/^# -- / {n = $$0; gsub(/(^# -- | -+$$)/, "", n); printf "\n$(BOLD)%s$(RESET)\n", n} \
		/^[a-zA-Z_-]+:.*## / {printf "  $(CYAN)make %-10s$(RESET) %s\n", $$1, $$2} \
		END {printf "\n"}' $(MAKEFILE_LIST)
