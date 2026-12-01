.PHONY: test project mac ios package clean

TEAM ?=
DERIVED ?= build
DEVICE ?=

test:
	python3 -m unittest discover -s tests -v
	node --test tests/*.test.js

project:
	cd mobile && xcodegen generate

mac: project
	xcodebuild -project mobile/TouchLink.xcodeproj -scheme TouchLinkMac \
		-configuration Release -derivedDataPath $(DERIVED) \
		$(if $(TEAM),DEVELOPMENT_TEAM=$(TEAM) CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates) build

ios: project
	@test -n "$(DEVICE)" || (echo "usage: make ios DEVICE=<udid> TEAM=<team id>" && exit 1)
	@test -n "$(TEAM)" || (echo "TEAM is required for device builds (Xcode → Signing & Capabilities)" && exit 1)
	xcodebuild -project mobile/TouchLink.xcodeproj -scheme TouchLink \
		-destination 'id=$(DEVICE)' -derivedDataPath $(DERIVED) \
		DEVELOPMENT_TEAM=$(TEAM) CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates build
	xcrun devicectl device install app --device $(DEVICE) \
		$(DERIVED)/Build/Products/Debug-iphoneos/TouchLink.app

package: mac
	rm -rf dist && mkdir -p dist
	ditto -c -k --keepParent $(DERIVED)/Build/Products/Release/TouchLink.app dist/TouchLink-macOS.zip
	shasum -a 256 dist/TouchLink-macOS.zip

clean:
	rm -rf build dist
