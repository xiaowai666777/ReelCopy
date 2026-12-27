param([string]$Sdk=$env:ANDROID_HOME, [string]$Java=$env:JAVA_HOME, [string]$Keystore='', [switch]$TestOnly)
# Build an installable local test APK without needing a Gradle daemon or external Maven repositories.
$ErrorActionPreference='Stop'
$src = Join-Path $PSScriptRoot 'app\src\main'
$work = Join-Path $PSScriptRoot ("build\direct\"+[Guid]::NewGuid().ToString('N'))
$output = [IO.Path]::GetFullPath("$PSScriptRoot\..\..\dist\Android")
if (!$Java -and (Test-Path -LiteralPath "$env:ProgramFiles\Java\jdk-17\bin\javac.exe")) {$Java="$env:ProgramFiles\Java\jdk-17"}
if ($Java) {
    $env:JAVA_HOME=$Java
    $env:PATH="$Java\bin;$env:PATH"
}
if (!(Get-Command javac.exe -ErrorAction SilentlyContinue)) {throw 'JAVA_HOME must point to JDK 17+'}
function Invoke-Compiler([string]$Tool,[string[]]$Parameters) {
    & $Tool @Parameters
    if ($LASTEXITCODE -ne 0) { throw "$Tool failed with $LASTEXITCODE" }
}
$checks=Join-Path $work 'test'
New-Item -ItemType Directory -Force -Path $checks | Out-Null
Invoke-Compiler 'javac.exe' @('-encoding','UTF-8','-d',$checks,"$src\java\app\reelcopy\mobile\Media.java","$PSScriptRoot\tests\MediaTest.java")
Invoke-Compiler 'java.exe' @('-cp',$checks,'app.reelcopy.mobile.MediaTest')
if ($TestOnly) {return}
if (!$Sdk) {$Sdk=$env:ANDROID_SDK_ROOT}
if (!$Sdk) {$Sdk=[IO.Path]::GetFullPath("$PSScriptRoot\..\..\.tooling\sdk")}
$tools = Join-Path $Sdk 'build-tools\35.0.0'
$api = Join-Path $Sdk 'platforms\android-35\android.jar'
if (!(Test-Path -LiteralPath "$tools\aapt2.exe") -or !(Test-Path -LiteralPath $api)){throw 'Set ANDROID_HOME to an Android SDK including API 35 and Build Tools 35.0.0.'}
New-Item -ItemType Directory -Force -Path "$work\gen","$work\classes","$work\dex",$output | Out-Null
$manifest = [IO.File]::ReadAllText("$src\AndroidManifest.xml").Replace('<manifest xmlns:','<manifest package="app.reelcopy.mobile" xmlns:')
[IO.File]::WriteAllText("$work\AndroidManifest.xml",$manifest,[Text.UTF8Encoding]::new($false))
Invoke-Compiler "$tools\aapt2.exe" @('compile','--dir',"$src\res",'-o',"$work\resources.zip")
Invoke-Compiler "$tools\aapt2.exe" @('link','-o',"$work\app.apk",'-I',$api,'--manifest',"$work\AndroidManifest.xml",'--java',"$work\gen",'--min-sdk-version','26','--target-sdk-version','35','--version-code','110','--version-name','1.1.0',"$work\resources.zip")
$files = (Get-ChildItem -Path "$work\gen","$src\java" -Recurse -Filter '*.java').FullName
Invoke-Compiler 'javac.exe' (@('-J-Duser.language=en','-encoding','UTF-8','-source','8','-target','8','-bootclasspath',"$tools\core-lambda-stubs.jar;$api",'-d',"$work\classes") + $files)
Invoke-Compiler 'jar.exe' @('cf',"$work\classes.jar",'-C',"$work\classes",'.')
Invoke-Compiler "$tools\d8.bat" @('--release','--min-api','26','--lib',$api,'--output',"$work\dex","$work\classes.jar")
Invoke-Compiler 'jar.exe' @('uf',"$work\app.apk",'-C',"$work\dex",'classes.dex')
Invoke-Compiler "$tools\zipalign.exe" @('-f','4',"$work\app.apk","$work\aligned.apk")
if (!$Keystore) {
    $Keystore = Join-Path $PSScriptRoot 'build\reelcopy-local.keystore'
    if (!(Test-Path -LiteralPath $Keystore)) {
        Invoke-Compiler 'keytool.exe' @('-genkeypair','-noprompt','-alias','androiddebugkey','-keyalg','RSA','-keysize','2048','-validity','7300','-dname','CN=ReelCopy Local Test','-keystore',$Keystore,'-storepass','android','-keypass','android')
    }
}
$apk=Join-Path $output 'ReelCopy-Android.apk'
$sign=@('sign','--ks',$Keystore,'--v4-signing-enabled','true')
if ($Keystore -eq (Join-Path $PSScriptRoot 'build\reelcopy-local.keystore')) {
    $sign += @('--ks-pass','pass:android','--key-pass','pass:android')
}
Invoke-Compiler "$tools\apksigner.bat" ($sign + @('--out',$apk,"$work\aligned.apk"))
Invoke-Compiler "$tools\apksigner.bat" @('verify','--verbose','--v4-signature-file',"$apk.idsig",$apk)
Get-FileHash $apk -Algorithm SHA256
