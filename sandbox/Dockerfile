# Inspection tools for untrusted files. Isolation comes from how the container
# is started, so use bin/dsandbox (no network, read-only, no capabilities,
# resource limits) rather than a plain `run`.
FROM alpine:3.25

RUN apk add --no-cache \
      7zip bash binutils cabextract coreutils file findutils grep jq less \
      exiftool python3 ripgrep tar unzip vim xxd xz yara zstd

ENV HOME=/tmp
WORKDIR /input
USER nobody
CMD ["bash"]
