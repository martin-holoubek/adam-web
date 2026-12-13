# Image of docker/bin/site-check, built locally by the script (nothing is
# installed on the computer): Chromium from the Playwright image (the version
# must equal "playwright" in package.json), Python 3 for pages.py and the npm
# packages pinned in package-lock.json.
FROM mcr.microsoft.com/playwright:v1.65.2-noble

WORKDIR /opt/site-check
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund && npm cache clean --force
COPY entrypoint.sh forward.mjs pages.py browser.mjs ./

ENTRYPOINT ["sh", "/opt/site-check/entrypoint.sh"]
