version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

# Optional Google OAuth credentials (secrets/google_oauth.env) are injected
# by scripts/google_oauth_defines.sh.

flutter build ios --release -t lib/src/main.dart $(sh scripts/google_oauth_defines.sh) \
&& mkdir ~/Desktop/Payload \
&& cp -r build/ios/Release-iphoneos/Runner.app/ ~/Desktop/Payload/Runner.app/ \
&& cd ~/Desktop \
&& zip -ro AcervoHC_${version}.ipa Payload \
&& rm -rf Payload
