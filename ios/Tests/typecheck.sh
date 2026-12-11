#!/bin/bash
# Vérifie que toute l'app compile, sans Xcode, avec le SDK iOS (Mac Catalyst) des Command Line Tools.
# Usage : bash Tests/typecheck.sh [5|6]   (mode de langage Swift, 5 par défaut)
cd "$(dirname "$0")/.." || exit 1
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
MODE=${1:-5}
swiftc -typecheck -swift-version "$MODE" \
  -target arm64-apple-ios17.0-macabi -sdk "$SDK" \
  -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" \
  -I "$SDK/System/iOSSupport/usr/lib/swift" -L "$SDK/System/iOSSupport/usr/lib/swift" \
  $(find LidarPlan -name '*.swift')
