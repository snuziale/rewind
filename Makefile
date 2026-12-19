# Rewind - macOS Screen Recording App
# Makefile for building, testing, and validating

# Configuration
APP_NAME := Rewind
SCHEME := $(APP_NAME)
PROJECT := $(APP_NAME).xcodeproj
BUILD_DIR := build
DERIVED_DATA := $(BUILD_DIR)/DerivedData
CONFIGURATION := Release
PLATFORM := macosx
MIN_MACOS := 12.3

# Xcodebuild common flags
XCODEBUILD := xcodebuild
XCODE_FLAGS := -project $(PROJECT) \
               -scheme $(SCHEME) \
               -configuration $(CONFIGURATION) \
               -derivedDataPath $(DERIVED_DATA) \
               -destination 'platform=macOS'

# Colors for output
GREEN := \033[0;32m
RED := \033[0;31m
YELLOW := \033[0;33m
NC := \033[0m # No Color

.PHONY: icon help all build build-debug clean validate validate-syntax check-macos test archive install uninstall run lint format loc info

# Default target
.DEFAULT_GOAL := help

# Help
help:
	@echo "$(GREEN)Rewind Makefile$(NC)"
	@echo ""
	@echo "Usage: make [target]"
	@echo ""
	@echo "$(GREEN)Build:$(NC)"
	@echo "  $(YELLOW)build$(NC)            Build the app (Release configuration)"
	@echo "  $(YELLOW)build-debug$(NC)      Build the app (Debug configuration)"
	@echo "  $(YELLOW)run$(NC)              Build and run the app"
	@echo "  $(YELLOW)install$(NC)          Build and install to /Applications"
	@echo "  $(YELLOW)uninstall$(NC)        Remove from /Applications and clean up app data"
	@echo "  $(YELLOW)archive$(NC)          Create a release archive (.xcarchive)"
	@echo "  $(YELLOW)clean$(NC)            Remove build artifacts and derived data"
	@echo ""
	@echo "$(GREEN)Quality:$(NC)"
	@echo "  $(YELLOW)validate$(NC)         Validate project structure and required files"
	@echo "  $(YELLOW)validate-syntax$(NC)  Validate Swift syntax with the compiler"
	@echo "  $(YELLOW)test$(NC)             Run unit tests"
	@echo "  $(YELLOW)lint$(NC)             Check Swift code style (requires swiftlint)"
	@echo "  $(YELLOW)format$(NC)           Format Swift code (requires swift-format)"
	@echo ""
	@echo "$(GREEN)Info:$(NC)"
	@echo "  $(YELLOW)loc$(NC)              Count lines of code"
	@echo "  $(YELLOW)info$(NC)             Show project information and Xcode version"
	@echo "  $(YELLOW)help$(NC)             Show this help message"
	@echo ""
	@echo "$(GREEN)Shortcuts:$(NC)"
	@echo "  $(YELLOW)all$(NC)              Run validate + build"
	@echo ""

# Check if running on macOS
check-macos:
	@if [ "$$(uname)" != "Darwin" ]; then \
		echo "$(YELLOW)Warning: Not running on macOS. Build commands require macOS with Xcode.$(NC)"; \
		echo "$(YELLOW)You can still run: make validate, make loc, make info$(NC)"; \
	fi

# Validate project structure and Swift syntax
validate:
	@echo "$(GREEN)Validating project...$(NC)"
	@# Check project file exists
	@test -d $(PROJECT) || (echo "$(RED)Error: $(PROJECT) not found$(NC)" && exit 1)
	@echo "  ✓ Project file exists"
	@# Check all Swift files exist
	@for file in $(APP_NAME)/*.swift; do \
		test -f "$$file" || (echo "$(RED)Error: $$file not found$(NC)" && exit 1); \
	done
	@echo "  ✓ All Swift source files present"
	@# Check Info.plist
	@test -f $(APP_NAME)/Info.plist || (echo "$(RED)Error: Info.plist not found$(NC)" && exit 1)
	@echo "  ✓ Info.plist present"
	@# Check entitlements
	@test -f $(APP_NAME)/Rewind.entitlements || (echo "$(RED)Error: Entitlements not found$(NC)" && exit 1)
	@echo "  ✓ Entitlements present"
	@# Check Assets
	@test -d $(APP_NAME)/Assets.xcassets || (echo "$(RED)Error: Assets.xcassets not found$(NC)" && exit 1)
	@echo "  ✓ Assets.xcassets present"
	@# Validate project.pbxproj syntax (basic check)
	@grep -q "rootObject" $(PROJECT)/project.pbxproj || (echo "$(RED)Error: Invalid project.pbxproj$(NC)" && exit 1)
	@echo "  ✓ project.pbxproj valid"
	@# Check required imports in Swift files
	@grep -l "import ScreenCaptureKit" $(APP_NAME)/ScreenRecorder.swift > /dev/null || (echo "$(RED)Error: Missing ScreenCaptureKit import$(NC)" && exit 1)
	@echo "  ✓ Required imports present"
	@# Check @main entry point exists
	@grep -l "@main" $(APP_NAME)/RewindApp.swift > /dev/null || (echo "$(RED)Error: Missing @main entry point$(NC)" && exit 1)
	@echo "  ✓ App entry point defined"
	@echo "$(GREEN)Validation complete!$(NC)"

# Validate Swift syntax (requires macOS with Swift)
validate-syntax: check-macos
	@echo "$(GREEN)Validating Swift syntax...$(NC)"
	@if command -v swiftc >/dev/null 2>&1; then \
		for file in $(APP_NAME)/*.swift $(APP_NAME)/Core/*.swift; do \
			echo "  Checking $$file..."; \
			swiftc -parse $$file 2>&1 || true; \
		done; \
		echo "$(GREEN)Syntax validation complete!$(NC)"; \
	else \
		echo "$(YELLOW)Swift compiler not available. Run on macOS with Xcode installed.$(NC)"; \
	fi

# Build Release
build:
	@echo "$(GREEN)Building $(APP_NAME) ($(CONFIGURATION))...$(NC)"
	@mkdir -p $(BUILD_DIR)
	$(XCODEBUILD) $(XCODE_FLAGS) build | tee $(BUILD_DIR)/build.log | tail -20
	@echo ""
	@echo "$(GREEN)Build complete!$(NC)"
	@echo "App location: $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/$(APP_NAME).app"
	@echo ""
	@echo "$(YELLOW)Tip: Run 'make install' to install to /Applications for stable permissions$(NC)"

# Build Debug
build-debug:
	@echo "$(GREEN)Building $(APP_NAME) (Debug)...$(NC)"
	@mkdir -p $(BUILD_DIR)
	$(XCODEBUILD) -project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Debug \
		-derivedDataPath $(DERIVED_DATA) \
		-destination 'platform=macOS' \
		build | tee $(BUILD_DIR)/build-debug.log | tail -20
	@echo ""
	@echo "$(GREEN)Debug build complete!$(NC)"

# Clean build artifacts
clean:
	@echo "$(GREEN)Cleaning...$(NC)"
	$(XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) clean 2>/dev/null || true
	rm -rf $(BUILD_DIR)
	rm -rf ~/Library/Developer/Xcode/DerivedData/$(APP_NAME)-*
	@echo "$(GREEN)Clean complete!$(NC)"

# Run unit tests (RewindCore package: no app launch, no screen recording permission needed)
test:
	@echo "$(GREEN)Running tests...$(NC)"
	swift test
	@echo "$(GREEN)Test run complete!$(NC)"

# Create archive for distribution
archive:
	@echo "$(GREEN)Creating archive...$(NC)"
	@mkdir -p $(BUILD_DIR)
	$(XCODEBUILD) -project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Release \
		-archivePath $(BUILD_DIR)/$(APP_NAME).xcarchive \
		archive
	@echo "$(GREEN)Archive created: $(BUILD_DIR)/$(APP_NAME).xcarchive$(NC)"

# Install to /Applications
install: build
	@echo "$(GREEN)Installing to /Applications...$(NC)"
	@killall $(APP_NAME) 2>/dev/null || true
	@rm -rf /Applications/$(APP_NAME).app
	@cp -R "$(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/$(APP_NAME).app" /Applications/
	@echo "$(GREEN)Installed to /Applications/$(APP_NAME).app$(NC)"
	@# Clear stale Screen Recording permission (old CDHash won't match new binary)
	@tccutil reset ScreenCapture com.rewind.app 2>/dev/null || true
	@echo ""
	@echo "$(YELLOW)Opening Screen Recording settings — please add Rewind to the list.$(NC)"
	@open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
	@sleep 1
	@open /Applications/$(APP_NAME).app

# Uninstall from /Applications and clean up app data
uninstall:
	@echo "$(GREEN)Uninstalling $(APP_NAME)...$(NC)"
	@# Kill the app if running
	@killall $(APP_NAME) 2>/dev/null || true
	@# Remove from /Applications
	@if [ -d "/Applications/$(APP_NAME).app" ]; then \
		rm -rf "/Applications/$(APP_NAME).app"; \
		echo "  ✓ Removed /Applications/$(APP_NAME).app"; \
	else \
		echo "  $(YELLOW)Not installed in /Applications$(NC)"; \
	fi
	@# Remove UserDefaults
	@defaults delete com.rewind.app 2>/dev/null || true
	@echo "  ✓ Removed app preferences"
	@# Remove Screen Recording TCC permission
	@tccutil reset ScreenCapture com.rewind.app 2>/dev/null || true
	@echo "  ✓ Removed Screen Recording permission"
	@# Remove Xcode derived data for this project
	@rm -rf ~/Library/Developer/Xcode/DerivedData/$(APP_NAME)-*
	@echo "  ✓ Removed Xcode derived data"
	@echo "$(GREEN)Uninstall complete!$(NC)"

# Build and run
run: build
	@echo "$(GREEN)Launching $(APP_NAME)...$(NC)"
	@open "$(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/$(APP_NAME).app"

# Lint Swift code (requires swiftlint)
lint:
	@echo "$(GREEN)Linting Swift code...$(NC)"
	@if command -v swiftlint >/dev/null 2>&1; then \
		swiftlint lint $(APP_NAME) Tests; \
	else \
		echo "$(YELLOW)swiftlint not installed. Install with: brew install swiftlint$(NC)"; \
	fi

# Format Swift code (requires swift-format)
format:
	@echo "$(GREEN)Formatting Swift code...$(NC)"
	@if command -v swift-format >/dev/null 2>&1; then \
		swift-format -i -r $(APP_NAME) Tests; \
		echo "$(GREEN)Formatting complete!$(NC)"; \
	else \
		echo "$(YELLOW)swift-format not installed. Install with: brew install swift-format$(NC)"; \
	fi

# Regenerate the app icon PNGs from scripts/generate-app-icon.swift
icon:
	@mkdir -p build
	@swiftc -O -parse-as-library scripts/generate-app-icon.swift Rewind/RewindGlyph.swift -o build/generate-app-icon
	@build/generate-app-icon Rewind/Assets.xcassets/AppIcon.appiconset

# Count lines of code
loc:
	@echo "$(GREEN)Lines of code:$(NC)"
	@echo ""
	@find $(APP_NAME) Tests -name '*.swift' | xargs wc -l | sort -n
	@echo ""
	@echo "Total Swift files: $$(find $(APP_NAME) Tests -name '*.swift' | wc -l | tr -d ' ')"

# Show project information
info:
	@echo "$(GREEN)Project Information$(NC)"
	@echo ""
	@echo "App Name:        $(APP_NAME)"
	@echo "Project:         $(PROJECT)"
	@echo "Min macOS:       $(MIN_MACOS)"
	@echo "Build Dir:       $(BUILD_DIR)"
	@echo ""
	@echo "$(GREEN)Source Files:$(NC)"
	@ls -la $(APP_NAME)/*.swift
	@echo ""
	@echo "$(GREEN)Xcode Version:$(NC)"
	@xcodebuild -version
