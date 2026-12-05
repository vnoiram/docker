#!/bin/sh
# mermaid-cli wrapper that points Puppeteer at the system Chromium.
exec /opt/mermaid/bin/mmdc -p /opt/mermaid/puppeteer.json "$@"
