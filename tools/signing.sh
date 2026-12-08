# Signing identity for build.sh, release.sh and tools/add_*.sh (sourced, not run).
#
# Default: ad-hoc signature, as before. With an Apple Developer ID certificate in the login keychain:
#   RONDELLE_SIGN_ID="Developer ID Application: <name> (<TEAMID>)" ./build.sh
# Developer ID adds a secure timestamp (required by notarization). Hardened Runtime is always on.
SIGN_ID="${RONDELLE_SIGN_ID:--}"
SIGN_ARGS=(--force --options runtime --sign "$SIGN_ID")
if [[ "$SIGN_ID" != "-" ]]; then
    SIGN_ARGS+=(--timestamp)
    if ! security find-identity -v -p codesigning | grep -qF "\"$SIGN_ID\""; then
        echo "Signing identity «$SIGN_ID» not found in the keychain (security find-identity -v -p codesigning)." >&2
        exit 1
    fi
fi
