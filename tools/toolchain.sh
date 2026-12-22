# Sourced by tools/build.sh and tools/preflight.sh: one toolchain and SDK for every step.
# macOS picks the app's look (buttons, window background) from the SDK version stamped in the
# executable, so the stamp has to be the SDK really used.
#
# DEVELOPER_DIR wins. Otherwise a Mac that has only its Command Line Tools selected uses the
# full Xcode beside them, whose SDK is the newer one.
if [ -z "${DEVELOPER_DIR:-}" ]; then
  case "$(xcode-select -p 2>/dev/null)" in
    */CommandLineTools*)
      if [ -d /Applications/Xcode.app/Contents/Developer ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
      fi ;;
  esac
fi
# Use the selected developer directory's SDK for both compilers. Without an
# explicit SDK, clang may pick a newer Command Line Tools SDK its linker cannot read.
if [ -z "${SDKROOT:-}" ]; then
  SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
fi
export SDKROOT
SDK_VERSION=$(/usr/libexec/PlistBuddy -c 'Print Version' "$SDKROOT/SDKSettings.plist")
