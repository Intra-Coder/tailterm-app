#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/project.sh"
python3 -B "$ios/Scripts/prova_network.py" probe "$work" "$1"
