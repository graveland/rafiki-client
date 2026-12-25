PROJECT := Rafiki.xcodeproj
XCODEBUILD := xcodebuild -quiet -project $(PROJECT) -scheme Rafiki -derivedDataPath build/xcode CODE_SIGNING_ALLOWED=NO
SWIFT_FILES := App RafikiKit/Sources RafikiKit/Tests RafikiKit/Package.swift

.PHONY: check lint test-kit build-macos build-ios
check: lint test-kit build-macos build-ios ## Everything that must pass before a merge.

lint:
	swift format lint --strict --recursive $(SWIFT_FILES)

test-kit:
	swift test --package-path RafikiKit

build-macos:
	$(XCODEBUILD) -destination 'generic/platform=macOS' build

build-ios:
	$(XCODEBUILD) -destination 'generic/platform=iOS' build
