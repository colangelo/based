# Build Based from source (macOS 26, Xcode 27). Derived data goes to ./build.

derived := justfile_directory() / "build"
app := env_var('HOME') / "Applications/Based.app"

default:
    @just --list

# Release build, ad-hoc signed.
build:
    mkdir -p "{{ derived }}"
    xcodebuild -project Based.xcodeproj -scheme Based -configuration Release -derivedDataPath "{{ derived }}" \
        CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
        build > "{{ derived }}/build.log" 2>&1 || { grep -E "error:" "{{ derived }}/build.log" | sort -u; exit 1; }
    @grep "BUILD SUCCEEDED" "{{ derived }}/build.log"

# The version Based shows (MARKETING_VERSION).
version:
    @grep -o '"MARKETING_VERSION": "[^"]*"' Based.xcodeproj/project.xcproj | cut -d'"' -f4

# Build, then copy the app to ~/Applications, ad-hoc signed.
install: build
    -osascript -e 'tell application "Based" to quit'
    sleep 2
    rm -rf "{{ app }}"
    ditto "{{ derived }}/Build/Products/Release/Based.app" "{{ app }}"
    codesign --force --deep --sign - --timestamp=none "{{ app }}"
    xattr -dr com.apple.quarantine "{{ app }}"
