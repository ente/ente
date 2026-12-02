#!/bin/bash

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${GREEN}Building Ente Auth RPM package${NC}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

cd "$PROJECT_ROOT"

FULL_VERSION=$(grep -E "^version:" pubspec.yaml | cut -d' ' -f2)
VERSION=$(echo "$FULL_VERSION" | cut -d'+' -f1)
if [ -z "$VERSION" ]; then
    echo -e "${RED}Error: Could not extract version from pubspec.yaml${NC}"
    exit 1
fi

echo -e "${YELLOW}Full Version: ${FULL_VERSION}${NC}"
echo -e "${YELLOW}RPM Version: ${VERSION}${NC}"

STAGING_DIR="dist/rpm-staging"
OUTPUT_DIR="dist/$FULL_VERSION"
HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
    x86_64) FLUTTER_ARCH="x64" ;;
    aarch64|arm64) FLUTTER_ARCH="arm64" ;;
    *)
        echo -e "${RED}Error: Unsupported architecture: ${HOST_ARCH}${NC}"
        exit 1
        ;;
esac
BUNDLE_DIR="build/linux/${FLUTTER_ARCH}/release/bundle"

if [ -d "$STAGING_DIR" ]; then
    echo -e "${YELLOW}Cleaning existing staging directory...${NC}"
    rm -rf "$STAGING_DIR"
fi

echo -e "${YELLOW}Creating staging directories...${NC}"
mkdir -p "$STAGING_DIR/usr/share/enteauth"
mkdir -p "$STAGING_DIR/usr/share/metainfo"
mkdir -p "$STAGING_DIR/usr/share/pixmaps"
mkdir -p "$STAGING_DIR/usr/share/applications"
mkdir -p "$STAGING_DIR/usr/share/polkit-1/actions"
mkdir -p "$STAGING_DIR/usr/bin"

mkdir -p "$OUTPUT_DIR"

if [ ! -d "$BUNDLE_DIR" ]; then
    echo -e "${RED}Error: Build directory not found at $BUNDLE_DIR${NC}"
    echo -e "${YELLOW}Please run 'flutter build linux --release' first${NC}"
    exit 1
fi

echo -e "${YELLOW}Copying Flutter build files...${NC}"
cp -r "$BUNDLE_DIR"/* "$STAGING_DIR/usr/share/enteauth/"

echo -e "${YELLOW}Copying metainfo file...${NC}"
cp linux/packaging/enteauth.appdata.xml "$STAGING_DIR/usr/share/metainfo/"

echo -e "${YELLOW}Copying icon...${NC}"
cp "assets/generation-icons/icon-windows-linux.png" "$STAGING_DIR/usr/share/pixmaps/io.ente.auth.png"

echo -e "${YELLOW}Copying desktop file...${NC}"
cp linux/packaging/enteauth.desktop "$STAGING_DIR/usr/share/applications/"

echo -e "${YELLOW}Copying Polkit policy...${NC}"
install -D -m 0644 assets/polkit/com.ente.auth.policy "$STAGING_DIR/usr/share/polkit-1/actions/com.ente.auth.policy"

echo -e "${YELLOW}Creating symlink...${NC}"
ln -s /usr/share/enteauth/enteauth "$STAGING_DIR/usr/bin/enteauth"

if ! command -v fpm &> /dev/null; then
    echo -e "${RED}Error: fpm is not installed${NC}"
    echo -e "${YELLOW}Install it with: gem install fpm${NC}"
    exit 1
fi

echo -e "${YELLOW}Building RPM package...${NC}"
fpm -s dir -t rpm \
  -n enteauth \
  -v "$VERSION" \
  --vendor "Ente" \
  --maintainer "Ente Developers <auth@ente.com>" \
  --license "AGPLv3" \
  --url "https://github.com/ente/ente" \
  --description "2FA app with free end-to-end encrypted backup and sync" \
  --category "Application/Utility" \
  --depends sqlite-libs \
  --depends libsecret \
  --depends 'libcurl.so.4()(64bit)' \
  --depends 'libayatana-appindicator3.so.1()(64bit)' \
  --depends 'libayatana-indicator3.so.7()(64bit)' \
  --depends 'libayatana-ido3-0.4.so.0()(64bit)' \
  --depends polkit \
  -C "$STAGING_DIR" \
  -p "$OUTPUT_DIR/enteauth-VERSION.ARCH.rpm" \
  .

echo -e "${YELLOW}Cleaning up staging directory...${NC}"
rm -rf "$STAGING_DIR"

RPM_FILE=$(ls "$OUTPUT_DIR"/enteauth-*.rpm 2>/dev/null | head -n1)
if [ -f "$RPM_FILE" ]; then
    RPM_SIZE=$(du -h "$RPM_FILE" | cut -f1)
    echo -e "${GREEN}✓ RPM package created successfully!${NC}"
    echo -e "${GREEN}  Location: $RPM_FILE${NC}"
    echo -e "${GREEN}  Size: $RPM_SIZE${NC}"
    echo ""
    echo -e "${YELLOW}Install with:${NC}"
    echo -e "  sudo rpm -ivh $RPM_FILE"
else
    echo -e "${RED}Error: RPM package not found${NC}"
    exit 1
fi
