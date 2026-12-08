version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

# Optional Google OAuth credentials (secrets/google_oauth.env) are injected
# by scripts/google_oauth_defines.sh.

flutter build apk -t lib/src/main.dart --split-per-abi $(sh scripts/google_oauth_defines.sh) \
&& cp build/app/outputs/apk/release/app-arm64-v8a-release.apk ~/Desktop/AcervoHC-${version}-arm64-v8a.apk \
&& cp build/app/outputs/apk/release/app-armeabi-v7a-release.apk ~/Desktop/AcervoHC-${version}-armeabi-v7a.apk \
&& cp build/app/outputs/apk/release/app-x86_64-release.apk ~/Desktop/AcervoHC-${version}-x86_64.apk \
