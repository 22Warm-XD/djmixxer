#!/bin/zsh
# Собирает build/djmixxer.app. Для проверок: APP=build/dev.app ID=local.djmixxer.dev NAME=djmixxer-dev
set -e
cd "${0:A:h}/.."
swift build -c release --product djmixxer
app=${APP:-build/djmixxer.app}
id=${ID:-local.djmixxer}
name=${NAME:-djmixxer}
mkdir -p $app/Contents/MacOS $app/Contents/Resources
rm -f $app/Contents/MacOS/djmixxer # новый файл, чтобы не портить уже запущенную программу
cp "$(swift build -c release --show-bin-path)/djmixxer" $app/Contents/MacOS/djmixxer
if [[ ! -f build/djmixxer.icns ]]; then
  swift scripts/icon.swift build/djmixxer.iconset
  iconutil -c icns build/djmixxer.iconset -o build/djmixxer.icns
fi
cp build/djmixxer.icns $app/Contents/Resources/djmixxer.icns
cat > $app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleExecutable</key><string>djmixxer</string>
<key>CFBundleIconFile</key><string>djmixxer</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>Чтобы играть музыку с внешнего диска</string>
<key>NSDesktopFolderUsageDescription</key><string>Чтобы открыть музыку, которую ты выбрал</string>
<key>NSDownloadsFolderUsageDescription</key><string>Чтобы открыть музыку, которую ты выбрал</string>
<key>NSDocumentsFolderUsageDescription</key><string>Чтобы открыть музыку, которую ты выбрал</string>
</dict></plist>
P
# Рабочий стол синхронизируется с iCloud, и он вешает на файлы метки, с которыми подпись не проходит.
# Поэтому подписываем копию в стороне, а сюда кладём уже подписанное.
stage=$(mktemp -d)/djmixxer.app
ditto --noextattr --norsrc $app $stage
xattr -cr $stage
codesign --force --sign - $stage
codesign --verify --strict $stage
rm -f $app/Contents/MacOS/djmixxer
ditto --noextattr --norsrc $stage/Contents $app/Contents
codesign --verify $app
echo "Готово: $PWD/$app"
