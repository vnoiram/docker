# Network troubleshooting toolbox. Attach to another container's netns:
#   docker run --rm -it --net container:<name> local/nettools
FROM alpine:3.25

RUN apk add --no-cache \
      bash bind-tools busybox-extras ca-certificates conntrack-tools curl \
      ethtool iperf3 iproute2 iptables iputils jq mtr netcat-openbsd \
      nftables nmap nmap-ncat openssl socat strace tcpdump tcptraceroute \
      tshark wget whois

CMD ["bash"]
