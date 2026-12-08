version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

# Optional Google OAuth credentials (secrets/google_oauth.env) are injected
# by scripts/google_oauth_defines.sh.

flutter build linux --release -t lib/src/main.dart $(sh scripts/google_oauth_defines.sh) \
&& mkdir ~/Desktop/AcervoHC_${version} \
&& cp -r build/linux/x64/release/bundle/* ~/Desktop/AcervoHC_${version}/ \
&& cd ~/Desktop \
&& zip -ro AcervoHC_${version}.zip AcervoHC_${version} \
&& rm -rf mkdir ~/Desktop/AcervoHC_${version}
