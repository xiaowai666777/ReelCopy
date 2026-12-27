#!/bin/bash
# Run on a Mac with the full Xcode selected. Uses only temporary fixtures and a generic simulator build.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
    echo "需要 macOS 与 Xcode。"
    exit 1
fi
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
plutil -lint -- Resources/Info.plist Mobile/iOS/Info.plist Mobile/iOS/ReelCopy.xcodeproj/project.pbxproj
swift test
sources=(
    Sources/ReelCopy/Models/AppSettings.swift
    Sources/ReelCopy/Models/MediaAsset.swift
    Sources/ReelCopy/Models/MediaKind.swift
    Sources/ReelCopy/Models/NamingRule.swift
    Sources/ReelCopy/Models/NamingToken.swift
    Sources/ReelCopy/Models/CopyItemRecord.swift
    Sources/ReelCopy/Models/CopyTask.swift
    Sources/ReelCopy/Models/ShootingSession.swift
    Sources/ReelCopy/Services/HashService.swift
    Sources/ReelCopy/Services/DedupService.swift
    Sources/ReelCopy/Services/CopyEngine.swift
    Sources/ReelCopy/Services/SafeDestination.swift
    Sources/ReelCopy/Services/SessionClassifier.swift
    Sources/ReelCopy/Services/NamingEngine.swift
    Sources/ReelCopy/Services/LocalArchive.swift
    Sources/ReelCopy/Models/CopyLog.swift
    Mobile/iOS/PhonePlan.swift
    Tests/Portable/Checks.swift
    Tests/Portable/Run.swift
)
mkdir -p .build/verification
xcrun --sdk macosx swiftc -swift-version 5 -D PHONE_PLAN_TESTS -parse-as-library \
    "${sources[@]}" -o .build/verification/CopyChecks
.build/verification/CopyChecks
bash build.sh release
xcodebuild -project Mobile/iOS/ReelCopy.xcodeproj -scheme ReelCopyPhone \
    -configuration Debug -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$PWD/.build/ios" CODE_SIGNING_ALLOWED=NO build
echo "已构建 dist/ReelCopy.app 与 .build/ios/Build/Products/Debug-iphonesimulator/ReelCopyPhone.app"
