#!/bin/sh
# Prints the --dart-define flags that embed the Google OAuth credentials used by
# Google Drive sync, so every device that installs the build can sign in with a
# single tap.
#
# Copy secrets/google_oauth.env.example to secrets/google_oauth.env and fill in
# the values of ONE "Desktop app" OAuth client created in Google Auth Platform
# (console.cloud.google.com). The file is in .gitignore.
#
# Usage (from the repository root):
#   flutter build apk $(sh scripts/google_oauth_defines.sh)
#
# Desktop OAuth client secrets are not treated as confidential by Google (they
# ship inside every installed copy of the app); PKCE plus the loopback redirect
# are what protect the flow.
set -u

root=$(dirname "$0")/..
env_file="$root/secrets/google_oauth.env"

if [ ! -f "$env_file" ]; then
  exit 0
fi

GOOGLE_OAUTH_CLIENT_ID=""
GOOGLE_OAUTH_CLIENT_SECRET=""

# The file only assigns plain values, e.g. GOOGLE_OAUTH_CLIENT_ID=123-abc...
. "$env_file"

defines=""
if [ -n "${GOOGLE_OAUTH_CLIENT_ID:-}" ]; then
  defines="$defines --dart-define=GOOGLE_OAUTH_CLIENT_ID=$GOOGLE_OAUTH_CLIENT_ID"
fi
if [ -n "${GOOGLE_OAUTH_CLIENT_SECRET:-}" ]; then
  defines="$defines --dart-define=GOOGLE_OAUTH_CLIENT_SECRET=$GOOGLE_OAUTH_CLIENT_SECRET"
fi

printf '%s' "$defines"
