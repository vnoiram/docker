#!/bin/sh
set -eu

# Host keys are generated per container so they are never baked into the image.
ssh-keygen -A >/dev/null

if [ -n "${AUTHORIZED_KEYS:-}" ]; then
    install -d -m 700 -o user -g user /home/user/.ssh
    printf '%s\n' "$AUTHORIZED_KEYS" > /home/user/.ssh/authorized_keys
    chown user:user /home/user/.ssh/authorized_keys
    chmod 600 /home/user/.ssh/authorized_keys
fi

if [ ! -s /home/user/.ssh/authorized_keys ] && [ ! -s /etc/ssh/authorized_keys.d/user ]; then
    echo "warning: no authorized key configured; set AUTHORIZED_KEYS or mount /etc/ssh/authorized_keys.d/user" >&2
fi

exec "$@"
