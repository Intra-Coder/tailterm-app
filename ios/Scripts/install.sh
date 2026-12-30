#!/bin/bash
set -euo pipefail
if [[ $# != 3 || -z $1 || -z $2 || -z $3 ]]; then
    echo "Usage: $0 PERSONAL_TEAM_ID DEVICE_UDID BUNDLE_ID" >&2
    exit 2
fi
team=$1
device=$2
bundle=$3
source "$(dirname "$0")/project.sh"
generate
"$ios/Scripts/transport.sh" "$work" product
"${build[@]}" -configuration Debug -destination "platform=iOS,id=$device" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    "DEVELOPMENT_TEAM=$team" "PRODUCT_BUNDLE_IDENTIFIER=$bundle" build
xcrun devicectl device install app --device "$device" "$work/DerivedData/Build/Products/Debug-iphoneos/Tailterm.app"
