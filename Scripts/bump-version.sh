#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
project=Murr.xcodeproj/project.pbxproj

# Debug and Release must agree before advancing the shared build number.
current=$(awk '$1 == "CURRENT_PROJECT_VERSION" {print $3}' "$project" | sort -u)
if [[ ! "$current" =~ ^([0-9]+)\;$ ]]; then
    echo "Expected one shared numeric build number in $project" >&2
    exit 1
fi
build=$((10#${BASH_REMATCH[1]} + 1))
version="$(date +%y.%m%d).$build"
sed -i '' -E \
    -e "s/CURRENT_PROJECT_VERSION = [0-9]+;/CURRENT_PROJECT_VERSION = $build;/" \
    -e "s/MARKETING_VERSION = [0-9.]+;/MARKETING_VERSION = $version;/" \
    "$project"
echo "$version"
