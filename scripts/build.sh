#!/bin/bash
#
# Rewind Build Script
# Builds, validates, and optionally runs the Rewind app
#

set -e

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
NC='\033[0m'

# Configuration
APP_NAME="Rewind"
PROJECT="Rewind.xcodeproj"
SCHEME="Rewind"
BUILD_DIR="build"
DERIVED_DATA="$BUILD_DIR/DerivedData"

# Parse arguments
ACTION="${1:-build}"
CONFIGURATION="${2:-Release}"

print_usage() {
    echo "Usage: $0 [action] [configuration]"
    echo ""
    echo "Actions:"
    echo "  build     - Build the app (default)"
    echo "  run       - Build and run the app"
    echo "  clean     - Clean build artifacts"
    echo "  validate  - Validate project structure"
    echo "  archive   - Create release archive"
    echo "  install   - Install to /Applications"
    echo ""
    echo "Configuration:"
    echo "  Debug     - Debug build"
    echo "  Release   - Release build (default)"
}

check_requirements() {
    if [[ "$(uname)" != "Darwin" ]]; then
        echo -e "${RED}Error: This script requires macOS${NC}"
        exit 1
    fi

    if ! command -v xcodebuild &> /dev/null; then
        echo -e "${RED}Error: Xcode command line tools not installed${NC}"
        echo "Install with: xcode-select --install"
        exit 1
    fi
}

validate_project() {
    echo -e "${GREEN}Validating project...${NC}"

    # Check project exists
    if [[ ! -d "$PROJECT" ]]; then
        echo -e "${RED}Error: $PROJECT not found${NC}"
        exit 1
    fi
    echo "  ✓ Project file exists"

    # Check Swift files
    for file in "$APP_NAME"/*.swift; do
        if [[ ! -f "$file" ]]; then
            echo -e "${RED}Error: $file not found${NC}"
            exit 1
        fi
    done
    echo "  ✓ All Swift files present"

    # Check Info.plist
    if [[ ! -f "$APP_NAME/Info.plist" ]]; then
        echo -e "${RED}Error: Info.plist not found${NC}"
        exit 1
    fi
    echo "  ✓ Info.plist present"

    # Validate Swift syntax
    echo "  Checking Swift syntax..."
    for file in "$APP_NAME"/*.swift; do
        if ! swiftc -parse "$file" 2>/dev/null; then
            echo -e "${RED}Error: Syntax error in $file${NC}"
            swiftc -parse "$file"
            exit 1
        fi
    done
    echo "  ✓ Swift syntax valid"

    echo -e "${GREEN}Validation complete!${NC}"
}

build_app() {
    echo -e "${GREEN}Building $APP_NAME ($CONFIGURATION)...${NC}"

    mkdir -p "$BUILD_DIR"

    xcodebuild \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration "$CONFIGURATION" \
        -derivedDataPath "$DERIVED_DATA" \
        -destination 'platform=macOS' \
        build 2>&1 | tee "$BUILD_DIR/build.log"

    if [[ ${PIPESTATUS[0]} -ne 0 ]]; then
        echo -e "${RED}Build failed! Check $BUILD_DIR/build.log for details.${NC}"
        exit 1
    fi

    APP_PATH="$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME.app"
    echo -e "${GREEN}Build complete!${NC}"
    echo "App location: $APP_PATH"
}

run_app() {
    build_app
    echo -e "${GREEN}Launching $APP_NAME...${NC}"
    open "$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME.app"
}

clean_build() {
    echo -e "${GREEN}Cleaning...${NC}"
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" clean 2>/dev/null || true
    rm -rf "$BUILD_DIR"
    rm -rf ~/Library/Developer/Xcode/DerivedData/${APP_NAME}-*
    echo -e "${GREEN}Clean complete!${NC}"
}

archive_app() {
    echo -e "${GREEN}Creating archive...${NC}"
    mkdir -p "$BUILD_DIR"

    xcodebuild \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration Release \
        -archivePath "$BUILD_DIR/$APP_NAME.xcarchive" \
        archive

    echo -e "${GREEN}Archive created: $BUILD_DIR/$APP_NAME.xcarchive${NC}"
}

install_app() {
    build_app
    echo -e "${GREEN}Installing to /Applications...${NC}"
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME.app" /Applications/
    echo -e "${GREEN}Installed to /Applications/$APP_NAME.app${NC}"
}

# Main
cd "$(dirname "$0")/.."

case "$ACTION" in
    build)
        check_requirements
        validate_project
        build_app
        ;;
    run)
        check_requirements
        validate_project
        run_app
        ;;
    clean)
        clean_build
        ;;
    validate)
        check_requirements
        validate_project
        ;;
    archive)
        check_requirements
        validate_project
        archive_app
        ;;
    install)
        check_requirements
        validate_project
        install_app
        ;;
    help|--help|-h)
        print_usage
        ;;
    *)
        echo -e "${RED}Unknown action: $ACTION${NC}"
        print_usage
        exit 1
        ;;
esac
