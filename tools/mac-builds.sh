# Keep the host's build at the usual install path and the other Mac build beside it.
mac_app() {
  if [ "$1" = "$(uname -m)" ]; then
    printf 'dist/DisplayMind.app'
  else
    printf 'dist/%s/DisplayMind.app' "$1"
  fi
}

# Each disk image must have the same architecture in the app and its display helper.
check_mac_app() {
  for executable in DisplayMind displayplacer; do
    binary="$1/Contents/MacOS/$executable"
    if [ ! -x "$binary" ] || [ "$(lipo -archs "$binary")" != "$2" ]; then
      printf '%s must be an executable built for %s only\n' "$binary" "$2" >&2
      return 1
    fi
  done
  codesign --verify --deep --strict "$1"
}

# The SDK version macOS reads from the app's executable.
mac_app_sdk() {
  xcrun vtool -show-build "$1/Contents/MacOS/DisplayMind" | awk '$1 == "sdk" { print $2; exit }'
}
