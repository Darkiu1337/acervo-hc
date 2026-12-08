version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

# Optional Google OAuth credentials (secrets/google_oauth.env) are injected
# by scripts/google_oauth_defines.sh.

flutter build windows -t lib/src/main.dart $(sh scripts/google_oauth_defines.sh) \
&& cp -r build/windows/runner/Release/ ~/Desktop/AcervoHC_${version}_windows/ \
&& cd ~/Desktop \
&& zip -ro AcervoHC_${version}_windows.zip AcervoHC_${version}_windows \
&& rm -rf AcervoHC_${version}_windows
