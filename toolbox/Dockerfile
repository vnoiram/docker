# Everyday CLI tools for working on a mounted directory (/work).
FROM alpine:3.25

RUN apk add --no-cache \
      bash bat coreutils curl diffutils fd file findutils fzf git git-lfs \
      gnupg htop jq less make ncdu openssh-client patch rsync ripgrep \
      shellcheck tmux tree unzip vim xz yq zip zsh

WORKDIR /work
CMD ["bash"]
