#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
swift test --disable-sandbox --cache-path .build/cache -j 4
