#!/bin/bash
set -euo pipefail

. build/envsetup.sh

lunch  lineage_m12-cp2a-userdebug
m      bacon -j$(nproc)
