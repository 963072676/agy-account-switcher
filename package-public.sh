#!/bin/bash
set -euo pipefail

# Public build without a developer identity. For notarization use package.sh distribution.
exec bash "$(dirname "$0")/package.sh" adhoc
