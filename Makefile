# ZeroCut — build commands. Run `make help` to see them.
SWIFT ?= swift
# --disable-sandbox lets SwiftPM run inside sandboxed shells (CI, some editors); harmless elsewhere.
SWIFTFLAGS ?= --disable-sandbox
VERSION ?= $(shell git describe --tags --always --exclude latest 2>/dev/null || echo dev)

.PHONY: all app cli test run icon dist dmg install clean help

all: app ## Build the macOS app (ZeroCut.app)

app: ## Build ZeroCut.app in this folder (macOS)
	./build-app.sh

cli: ## Build the zerocut-cli command-line tool (macOS, Linux, Windows)
	$(SWIFT) build -c release $(SWIFTFLAGS) --product zerocut-cli
	@echo "Built $$($(SWIFT) build -c release $(SWIFTFLAGS) --show-bin-path)/zerocut-cli"

test: ## Run the tests (the lossless checks need ffmpeg installed)
	$(SWIFT) test $(SWIFTFLAGS)

run: app ## Build and open the app
	open ZeroCut.app

icon: ## Rebuild assets/AppIcon.icns from assets/logo.png (macOS)
	./scripts/make-icon.sh

dist: app cli ## Zip the app and the command-line tool into dist/
	mkdir -p dist
	ditto -c -k --keepParent ZeroCut.app dist/ZeroCut-$(VERSION)-macOS.zip
	cp "$$($(SWIFT) build -c release $(SWIFTFLAGS) --show-bin-path)/zerocut-cli" dist/zerocut-cli-$(VERSION)-macOS
	@ls -la dist

dmg: app ## Make dist/ZeroCut-<version>.dmg (drag-to-Applications disk image)
	./scripts/make-dmg.sh "$(VERSION)"

install: app ## Copy ZeroCut.app into /Applications
	ditto ZeroCut.app /Applications/ZeroCut.app

clean: ## Remove build output
	rm -rf ./.build ./ZeroCut.app ./dist

help: ## Show these commands
	@grep -E '^[a-z]+:.*##' $(MAKEFILE_LIST) | sed 's/:.*## /	/' | expand -t 10
