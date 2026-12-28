# Shared by the scripts of this folder, which CI runs (.github/workflows/e2e.yml). Sourced, never run by itself.
#
#   E2E_ID    names every container and the volume of one install, so that two installs on one host never meet
#   E2E_WORK  a folder of this install alone, outside the checkout: env files, certificate, what is uploaded
#   E2E_RUN   what run.sh sets for the installs of one run, so that all of them can be removed together

: "${E2E_ID:?}" "${E2E_WORK:?}"

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)

# Pinned by digest. PostgreSQL and Redis are the ones the services' own gates run; the Playwright image and
# @playwright/test (e2e/package.json) move together.
NODE_IMAGE='node:26.15.1@sha256:92161bd46fb90ae229ff170d73c37f231bb152f52d2264b72b8ac5d00c760f21'
NGINX_IMAGE='nginx:1.30.8@sha256:755983e0e0e568e4c86297cc91485d7a6f9fb73e42d8a19cdba3eac9e8b8cfc9'
POSTGRES_IMAGE='postgres:19.0@sha256:a3b48114862b375a73475637947e96ac529f8833eb805f85e9b3c7257e5f03e8'
REDIS_IMAGE='redis:8.10.3@sha256:91cc9227bca4d2f717b1ad33d2ebba8127c16b0c2ca731dd9e6010d7629227a5'
PLAYWRIGHT_IMAGE='mcr.microsoft.com/playwright:v1.66.1-noble@sha256:6e51ecafc37cbc4a35e851b5610767561f89e7f0de7d2e91032b74a24f854199'

LABEL="qpanel-e2e=$E2E_ID"
RUN_LABEL="qpanel-e2e-run=${E2E_RUN:-$E2E_ID}"
LABELS=(--label "$LABEL" --label "$RUN_LABEL")
SECRETS_VOLUME="$E2E_ID-secrets"
