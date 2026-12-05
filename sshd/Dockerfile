# Disposable SSH target for testing Ansible, rsync, scp, port forwarding, ...
# Public-key auth only. Provide keys via either:
#   -e AUTHORIZED_KEYS="$(cat ~/.ssh/id_ed25519.pub)"
#   -v ~/.ssh/id_ed25519.pub:/etc/ssh/authorized_keys.d/user:ro
FROM alpine:3.25

# The account is unlocked ("*" instead of "!") because sshd refuses
# pubkey logins for locked accounts; password login stays impossible.
RUN apk add --no-cache bash openssh-client openssh-server python3 rsync sudo tini \
 && adduser -D -s /bin/bash user \
 && sed -i 's/^user:!:/user:*:/' /etc/shadow \
 && echo 'user ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/user \
 && chmod 0440 /etc/sudoers.d/user \
 && mkdir -p /etc/ssh/authorized_keys.d

COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh /usr/local/bin/entrypoint.sh

EXPOSE 22
ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["/usr/sbin/sshd", "-D", "-e"]
