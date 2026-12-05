# Debian-based idle container: `run -d` it, then `exec` into it for debugging.
FROM debian:trixie-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      tini bash ca-certificates curl procps less vim-tiny iproute2 iputils-ping \
 && rm -rf /var/lib/apt/lists/*

# tini as PID 1 so `stop` returns immediately on SIGTERM.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sleep", "infinity"]
