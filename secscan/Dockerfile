# Security / hygiene scanners in one image, aimed at "is this safe to push?".
#   drun secscan              # run every scanner on $PWD
#   drun secscan --only gitleaks,trivy
# Scanner binaries are taken from their upstream images so Dependabot can
# bump each version independently.
FROM docker.io/zricethezav/gitleaks:v8.30.1 AS gitleaks
FROM docker.io/aquasec/trivy:0.77.0 AS trivy
FROM docker.io/hadolint/hadolint:v2.15.1 AS hadolint

FROM docker.io/semgrep/semgrep:1.188.0

# The mounted repo is owned by the host user; let git read it regardless.
RUN apk add --no-cache bash shellcheck \
 && git config --system --add safe.directory '*'

COPY --from=gitleaks /usr/bin/gitleaks /usr/local/bin/gitleaks
COPY --from=trivy /usr/local/bin/trivy /usr/local/bin/trivy
COPY --from=hadolint /bin/hadolint /usr/local/bin/hadolint
COPY secscan.sh /usr/local/bin/secscan

# Trivy's vulnerability DB and semgrep rules are cached here; mount a volume
# (-v secscan-cache:/cache) to avoid re-downloading on every run.
ENV TRIVY_CACHE_DIR=/cache/trivy \
    SEMGREP_SEND_METRICS=off \
    XDG_CACHE_HOME=/cache
RUN mkdir -p /cache && chmod 1777 /cache

WORKDIR /work
ENTRYPOINT ["/usr/local/bin/secscan"]
