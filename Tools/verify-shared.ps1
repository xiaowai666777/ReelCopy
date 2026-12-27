# Optional cross-platform regression test, requires Swift for Windows, MSVC and a Windows SDK.
param([string[]]$SwiftOptions=@())
$ErrorActionPreference = 'Stop'
Push-Location (Resolve-Path "$PSScriptRoot\..")
try {
    $sources = @(
        'Sources/ReelCopy/Models/AppSettings.swift'
        'Sources/ReelCopy/Models/MediaAsset.swift'
        'Sources/ReelCopy/Models/MediaKind.swift'
        'Sources/ReelCopy/Models/NamingRule.swift'
        'Sources/ReelCopy/Models/NamingToken.swift'
        'Sources/ReelCopy/Models/CopyItemRecord.swift'
        'Sources/ReelCopy/Models/CopyTask.swift'
        'Sources/ReelCopy/Models/ShootingSession.swift'
        'Sources/ReelCopy/Services/HashService.swift'
        'Sources/ReelCopy/Services/DedupService.swift'
        'Sources/ReelCopy/Services/CopyEngine.swift'
        'Sources/ReelCopy/Services/SafeDestination.swift'
        'Sources/ReelCopy/Services/SessionClassifier.swift'
        'Sources/ReelCopy/Services/NamingEngine.swift'
        'Sources/ReelCopy/Services/LocalArchive.swift'
        'Sources/ReelCopy/Models/CopyLog.swift'
        'Mobile/iOS/PhonePlan.swift'
        'Tests/Portable/Checks.swift'
        'Tests/Portable/Run.swift'
        'Tests/Portable/WindowsSHA256.swift'
    )
    New-Item -ItemType Directory -Path .build\verification -Force | Out-Null
    swiftc.exe -frontend -parse (Get-ChildItem Sources/ReelCopy -Filter *.swift -Recurse).FullName
    if ($LASTEXITCODE) {throw 'macOS Swift parse failed'}
    swiftc.exe -frontend -parse (Get-ChildItem Mobile/iOS -Filter *.swift).FullName
    if ($LASTEXITCODE) {throw 'iOS Swift parse failed'}
    if (Get-Command plutil.exe -ErrorAction SilentlyContinue) {
        plutil.exe -lint -- Mobile/iOS/Info.plist Resources/Info.plist Mobile/iOS/ReelCopy.xcodeproj/project.pbxproj
        if ($LASTEXITCODE) {throw 'Bad plist or Xcode project'}
    }
    swiftc.exe @SwiftOptions -swift-version 5 -whole-module-optimization -parse-as-library @sources -Xlinker bcrypt.lib -o .build/verification/CopyChecks.exe
    if ($LASTEXITCODE) {throw 'Swift compilation failed'}
    .\.build\verification\CopyChecks.exe
    if ($LASTEXITCODE) {throw 'Swift test failed'}
} finally { Pop-Location }
