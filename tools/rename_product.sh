#!/usr/bin/env bash
# Renames the product. Usage: tools/rename_product.sh "New Name" new-slug com.yourstudio.newname
# Runtime text comes from product.gd; this also updates project/export settings and file names.
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="$1"; SLUG="$2"; BUNDLE="${3:-com.example.$SLUG}"
FILE="$(echo "$NAME" | tr -d ' ')"
OLD_FILE=AIScreensaver
sed -i "s/^const NAME := .*/const NAME := \"$NAME\"/; s/^const SLUG := \"[^\"]*\"/const SLUG := \"$SLUG\"/" product.gd
sed -i "s/^config\/name=.*/config\/name=\"$NAME\"/; s/^config\/custom_user_dir_name=.*/config\/custom_user_dir_name=\"$SLUG\"/" project.godot
sed -i "s/$OLD_FILE/$FILE/g; s/^application\/product_name=.*/application\/product_name=\"$NAME\"/; s/^application\/file_description=.*/application\/file_description=\"$NAME\"/; s/^application\/bundle_identifier=.*/application\/bundle_identifier=\"$BUNDLE\"/" export_presets.cfg
sed -i "s/$OLD_FILE/$FILE/g" dist/linux/ai-screensaver.sh tools/build.sh
echo "Renamed to $NAME ($SLUG). Settings move to the new user folder name."
