#!/usr/bin/env bash
# dxd-ci: relay-site.yml relay-site site
# Only for signed main pushes in the offline DXD device container.
set -euo pipefail
(cd alexa-relay && npm test)
cd site
npm ci --offline --no-audit --no-fund
npx --offline astro build
