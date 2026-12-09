#!/usr/bin/env bash
# Embeds Silo's direct-connection engine (VDC.framework, the SiloDirect
# product of Lucid Engine) in the app without linking it.
#
# The app must not link the framework: its Go runtime would then start at
# launch for everyone. Vivid loads it with dlopen() the first time an eligible
# Silo server is about to be used (SiloDirectVDC.swift), so the project specs
# name the package product with `link: false, embed: false` and this phase
# copies and signs it instead.
#
# With no framework in the build products (a package without the product, or
# a platform it has no slice for) this does nothing, and the app has no
# engine: direct connections stay off and nothing else changes.
set -euo pipefail

name="VDC.framework"
source="${BUILT_PRODUCTS_DIR:?}/$name"
frameworks="${TARGET_BUILD_DIR:?}/${FRAMEWORKS_FOLDER_PATH:?}"
stamp="${DERIVED_FILE_DIR:?}/silo-direct-engine-stamp"
mkdir -p "$DERIVED_FILE_DIR"

if [ ! -d "$source" ]; then
  # A framework left by an earlier build must not ship in a build made
  # without one.
  rm -rf "$frameworks/$name"
  echo "note: $name is not in this build; Silo direct connections stay off"
  echo "absent" > "$stamp"
  exit 0
fi

mkdir -p "$frameworks"
rsync -a --delete --exclude Headers --exclude Modules --exclude PrivateHeaders "$source" "$frameworks/"
if [ "${CODE_SIGNING_ALLOWED:-YES}" = "YES" ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" \
    --preserve-metadata=identifier,flags --timestamp=none "$frameworks/$name"
fi
echo "embedded" > "$stamp"
echo "Embedded $name without linking it"
