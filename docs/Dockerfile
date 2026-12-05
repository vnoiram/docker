# Document toolchain: pandoc + LuaLaTeX with Japanese support (+ Mermaid).
#
# Targets:
#   base  pandoc, LuaLaTeX + luatexja, Noto CJK fonts, graphviz, md2pdf helper
#   full  base + mermaid-cli (mmdc) with headless Chromium
#
#   drun docs md2pdf README.md            # -> README.pdf
#   drun local/docs:full mmdc -i a.mmd -o a.svg

ARG DEBIAN_TAG=trixie-slim

FROM debian:${DEBIAN_TAG} AS base

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      fonts-noto-cjk fonts-noto-cjk-extra graphviz lmodern make pandoc poppler-utils \
      texlive-lang-japanese texlive-latex-extra texlive-latex-recommended \
      texlive-luatex \
 && rm -rf /var/lib/apt/lists/*

COPY md2pdf.sh /usr/local/bin/md2pdf

# Build the system-wide LuaTeX font cache once, so runs as any user are fast.
WORKDIR /tmp/warmup
RUN set -eux; \
    printf '%% sample\n\nこんにちは、**世界**。\n' > warmup.md; \
    md2pdf warmup.md; \
    test -s warmup.pdf; \
    rm -f warmup.md warmup.pdf

WORKDIR /work
CMD ["bash"]

# ---------------------------------------------------------------------------
FROM base AS full

ARG MERMAID_CLI_VERSION=latest
ENV PUPPETEER_SKIP_DOWNLOAD=1 \
    PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium

SHELL ["/bin/bash", "-o", "pipefail", "-c"]
RUN apt-get update \
 && apt-get install -y --no-install-recommends chromium nodejs npm \
 && rm -rf /var/lib/apt/lists/* \
 && npm install -g --prefix /opt/mermaid "@mermaid-js/mermaid-cli@${MERMAID_CLI_VERSION}" \
 && npm cache clean --force

COPY mmdc.sh /usr/local/bin/mmdc
COPY puppeteer.json /opt/mermaid/puppeteer.json

# Default target when --target is omitted.
FROM base
