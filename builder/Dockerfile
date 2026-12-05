# General-purpose build container.
#
# Targets (select with --target, default: base):
#   base  C/C++ toolchain, cmake/ninja/meson, autotools, python3, ccache
#   go    base + Go
#   rust  base + Rust (rustup, stable)
#   node  base + Node.js (+ corepack for pnpm/yarn)
#   full  base + Go + Rust + Node.js
#   win   base + MinGW-w64 cross compiler for Windows x86_64 (.exe)
#
# Builds run as a non-root user whose UID/GID match the host user
# (pass --build-arg UID=$(id -u) --build-arg GID=$(id -g)).

ARG DEBIAN_TAG=trixie-slim

FROM debian:${DEBIAN_TAG} AS base

ARG UID=1000
ARG GID=1000
ARG USERNAME=builder

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    CCACHE_DIR=/cache/ccache

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      autoconf automake bison build-essential ca-certificates ccache clang \
      cmake curl file flex gdb git gnupg libtool lld make meson ninja-build \
      patch pkg-config python3 python3-pip python3-venv sudo tini unzip \
      xz-utils zip \
 && rm -rf /var/lib/apt/lists/*

# Reuse an existing group/user with the requested IDs if the base image has one.
# A host UID/GID of 0 (building as root) falls back to 1000: root inside the
# container already has access to everything, and root must not be replaced.
RUN set -eux; \
    uid="${UID}"; gid="${GID}"; \
    if [ "${uid}" = 0 ]; then uid=1000; fi; \
    if [ "${gid}" = 0 ]; then gid=1000; fi; \
    if ! getent group "${gid}" >/dev/null; then groupadd -g "${gid}" "${USERNAME}"; fi; \
    if getent passwd "${uid}" >/dev/null; then \
        userdel -r "$(getent passwd "${uid}" | cut -d: -f1)"; \
    fi; \
    useradd -l -m -u "${uid}" -g "${gid}" -s /bin/bash "${USERNAME}"; \
    echo "${USERNAME} ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/builder; \
    chmod 0440 /etc/sudoers.d/builder; \
    mkdir -p /work /cache/ccache; \
    chown -R "${uid}:${gid}" /work /cache

WORKDIR /work
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
USER ${USERNAME}

# ---------------------------------------------------------------------------
FROM base AS go
ARG GO_VERSION=1.27.4
USER root
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${arch}.tar.gz" \
      | tar -C /usr/local -xz
ENV GOPATH=/cache/go \
    GOCACHE=/cache/go-build \
    PATH=/usr/local/go/bin:/cache/go/bin:${PATH}
ARG USERNAME=builder
USER ${USERNAME}

# ---------------------------------------------------------------------------
FROM base AS rust
ARG RUST_TOOLCHAIN=stable
ENV RUSTUP_HOME=/opt/rustup \
    CARGO_HOME=/opt/cargo \
    PATH=/opt/cargo/bin:${PATH}
USER root
RUN set -eux; \
    curl -fsSL https://sh.rustup.rs \
      | sh -s -- -y --no-modify-path --profile minimal \
           --default-toolchain "${RUST_TOOLCHAIN}" -c clippy -c rustfmt; \
    chmod -R a+rwX /opt/rustup /opt/cargo
ARG USERNAME=builder
USER ${USERNAME}

# ---------------------------------------------------------------------------
FROM base AS node
ARG NODE_MAJOR=26
ARG COREPACK_VERSION=latest
USER root
RUN set -eux; \
    curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash -; \
    apt-get install -y --no-install-recommends nodejs; \
    rm -rf /var/lib/apt/lists/*; \
    npm install -g "corepack@${COREPACK_VERSION}"; \
    npm cache clean --force; \
    corepack enable
ENV npm_config_cache=/cache/npm
ARG USERNAME=builder
USER ${USERNAME}

# ---------------------------------------------------------------------------
FROM base AS full
USER root
COPY --from=go /usr/local/go /usr/local/go
COPY --from=rust /opt/rustup /opt/rustup
COPY --from=rust /opt/cargo /opt/cargo
COPY --from=node /usr/lib/node_modules /usr/lib/node_modules
COPY --from=node /usr/bin/node /usr/bin/node
# COPY dereferences symlinks on some builders, so recreate the npm/corepack links.
RUN set -eux; \
    chmod -R a+rwX /opt/rustup /opt/cargo; \
    ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/bin/npm; \
    ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/bin/npx; \
    ln -s ../lib/node_modules/corepack/dist/corepack.js /usr/bin/corepack; \
    corepack enable; \
    node --version
ENV GOPATH=/cache/go \
    GOCACHE=/cache/go-build \
    RUSTUP_HOME=/opt/rustup \
    CARGO_HOME=/opt/cargo \
    npm_config_cache=/cache/npm \
    PATH=/usr/local/go/bin:/cache/go/bin:/opt/cargo/bin:${PATH}
ARG USERNAME=builder
USER ${USERNAME}

# ---------------------------------------------------------------------------
FROM base AS win
USER root
# The -posix variants provide std::thread / std::mutex support.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      binutils-mingw-w64-x86-64 g++-mingw-w64-x86-64-posix \
      gcc-mingw-w64-x86-64-posix mingw-w64-tools \
 && rm -rf /var/lib/apt/lists/*
COPY toolchains/mingw-w64-x86_64.cmake /opt/toolchains/mingw-w64-x86_64.cmake
# CMake >= 3.21 picks the toolchain up from the environment.
ENV CMAKE_TOOLCHAIN_FILE=/opt/toolchains/mingw-w64-x86_64.cmake \
    CC=x86_64-w64-mingw32-gcc-posix \
    CXX=x86_64-w64-mingw32-g++-posix
ARG USERNAME=builder
USER ${USERNAME}

# Default target when --target is omitted.
FROM base
