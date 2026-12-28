-include .env

PROJECT := Rafiki.xcodeproj
# Every package is public. Without these, the download of Sparkle's binary waits for an answer to a
# keychain question about github.com, and for an open Xcode that is asking the same.
PACKAGES := -packageAuthorizationProvider netrc -packageCachePath $(CURDIR)/build/package-cache
XCODEBUILD := xcodebuild -quiet $(PACKAGES) -project $(PROJECT) -scheme Rafiki -derivedDataPath build/xcode \
	CODE_SIGNING_ALLOWED=NO
SWIFT_FILES := App Notifications scripts/icon.swift RafikiKit/Sources RafikiKit/Tests RafikiKit/Package.swift

# Passed on the command line, not written to the project, so a deploy leaves the tree clean and
# About shows a commit without "-dirty". It is the number of commits, so that it rises with every
# release whatever the version: installed Mac apps compare only this number to find an update.
BUILD := $(or $(BUILD),$(shell git rev-list --count HEAD))
RELEASE := $(shell git describe --tags --exact-match --match 'v*-*' 2>/dev/null)
# Signing settings for the Mac archive, set by scripts/release-mac.sh.
MAC_SIGNING ?=
ARCHIVE := xcodebuild -quiet $(PACKAGES) -project $(PROJECT) -scheme Rafiki -derivedDataPath build/release \
	CURRENT_PROJECT_VERSION=$(BUILD)
EXPORT := xcodebuild -exportArchive -archivePath build/Rafiki.xcarchive -allowProvisioningUpdates
INSTALL_PATH := /Applications/Rafiki.app
# The device for `make sideload`. The first available one when empty.
DEVICE ?=

# The App Store Connect API key, from .env (see docs/development.md).
ifneq ($(ASC_KEY_ID),)
ASC_AUTH := -authenticationKeyPath $(ASC_KEY_PATH) -authenticationKeyID $(ASC_KEY_ID) \
	-authenticationKeyIssuerID $(ASC_ISSUER_ID)
endif

.PHONY: check released lint test-kit build-macos build-ios licenses licenses-check icon archive archive-macos upload deploy \
	deploy-ios deploy-macos sideload sideload-fast install-device tag clean
check: lint test-kit build-macos build-ios licenses-check ## Everything that must pass before a merge.

lint:
	swift format lint --strict --recursive $(SWIFT_FILES)

test-kit:
	swift test --package-path RafikiKit

build-macos:
	$(XCODEBUILD) -destination 'generic/platform=macOS' build

build-ios:
	$(XCODEBUILD) -destination 'generic/platform=iOS' build

licenses: build-macos ## Copy the licenses of the linked libraries into the app.
	scripts/licenses.sh

licenses-check: build-macos
	scripts/licenses.sh --check

icon: ## Render the app icon from scripts/icon.
	swift scripts/icon.swift App/Assets.xcassets/AppIcon.appiconset

archive:
	$(ARCHIVE) -allowProvisioningUpdates $(ASC_AUTH) -destination 'generic/platform=iOS' -archivePath build/Rafiki.xcarchive archive

archive-macos:
	$(ARCHIVE) $(MAC_SIGNING) -destination 'generic/platform=macOS' -archivePath build/Rafiki-macOS.xcarchive archive

released:
	@[ -n "$(RELEASE)" ] || { echo "This commit has no release tag. Run make tag."; exit 1; }

upload: released archive ## Build for the phone and upload to TestFlight.
	$(EXPORT) -exportOptionsPlist ExportOptions.plist -exportPath build/export $(ASC_AUTH)

deploy: deploy-macos deploy-ios

tag: ## Tag this commit as the next release for the pinned rafiki version, unless it has one.
	@scripts/tag.sh

deploy-ios: upload
	@echo "Uploaded. TestFlight shows the build once Apple has processed it."

deploy-macos: archive-macos ## Build, install in /Applications and (re)start it on this Mac.
	@APP=build/Rafiki-macOS.xcarchive/Products/Applications/Rafiki.app; \
	RUNNING='/Rafiki\.app/Contents/MacOS/Rafiki'; \
	[ -d "$$APP" ] || { echo "$$APP is not in the archive"; exit 1; }; \
	pkill -f "$$RUNNING"; \
	for _ in $$(seq 50); do pgrep -f "$$RUNNING" >/dev/null || break; sleep 0.1; done; \
	pkill -9 -f "$$RUNNING"; \
	rm -rf "$(INSTALL_PATH)" && cp -R "$$APP" "$(INSTALL_PATH)" && open "$(INSTALL_PATH)" && \
	echo "Started $(INSTALL_PATH), build $(BUILD)"

sideload: archive ## Install a release build on a connected phone, without TestFlight.
	$(MAKE) sideload-fast

sideload-fast: ## The same with the last archive, for a retry.
	$(EXPORT) -exportOptionsPlist ExportOptions-dev.plist -exportPath build/dev $(ASC_AUTH)
	$(MAKE) install-device

install-device:
	@ID="$(DEVICE)"; \
	[ -n "$$ID" ] || ID=$$(xcrun devicectl list devices 2>/dev/null | grep -vi unavailable \
		| grep -oE '[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}' | head -1); \
	[ -n "$$ID" ] || { echo "No device. Connect and unlock it, or pass DEVICE=<id>."; exit 1; }; \
	rm -rf build/dev/extracted && unzip -oq build/dev/Rafiki.ipa -d build/dev/extracted && \
	xcrun devicectl device install app --device "$$ID" build/dev/extracted/Payload/Rafiki.app

clean:
	rm -rf build/xcode build/release build/export build/dev build/*.xcarchive
