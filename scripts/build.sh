#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-dist/Translator.app}"
mkdir -p .build/ModuleCache "$APP/Contents/"{MacOS,Resources}
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -O -parse-as-library Sources/Translator/*.swift -o "$APP/Contents/MacOS/Translator"
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/BrandMark.swift scripts/MakeIcon.swift -o .build/make-icon
.build/make-icon .build/AppIcon.iconset
iconutil --convert icns .build/AppIcon.iconset --output "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Translator</string>
<key>CFBundleIdentifier</key><string>com.personal.translator</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleName</key><string>Translator</string>
<key>CFBundleDisplayName</key><string>Translator</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>16</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>仅在你主动开始语音输入或麦克风字幕时采集，本地识别，不保存录音。</string>
<key>NSSpeechRecognitionUsageDescription</key><string>在本机识别语音，用于听写和实时双语字幕。</string>
<key>NSScreenCaptureUsageDescription</key><string>用于用户主动开启的系统音频采集和截图OCR。</string>
<key>NSAudioCaptureUsageDescription</key><string>仅在用户主动开启字幕时采集系统音频。</string>
</dict></plist>
PLIST
cp -R ThirdPartyLicenses "$APP/Contents/Resources/"
if [ -x .build/CaptionASR/Helpers/CaptionASR ]; then
    if [ Tools/CaptionASR.cpp -nt .build/CaptionASR/Helpers/CaptionASR ]; then
        ./scripts/build-caption-asr.sh
    fi
    mkdir -p "$APP/Contents/Helpers" "$APP/Contents/Resources/MLX"
    cp .build/CaptionASR/Helpers/CaptionASR "$APP/Contents/Helpers/"
    cp .build/CaptionASR/Frameworks/*.dylib "$APP/Contents/Resources/MLX/"
    cp .build/CaptionASR/Frameworks/mlx.metallib "$APP/Contents/Resources/MLX/"
fi
codesign --force --sign - --identifier com.personal.translator "$APP"
codesign --verify --strict --verbose=2 "$APP"
plutil -lint "$APP/Contents/Info.plist"
echo "Built: $APP"
