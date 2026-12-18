# Home Desk OpenShell Sandbox Image
#
# Build context assumption: build from the repository root so `fixtures/` is
# available to COPY instructions:
#   docker build -f sandbox/Dockerfile -t home-desk-sandbox:local .

FROM python:3.13-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        coreutils \
        curl \
        findutils \
        iproute2 \
        jq \
        nftables \
    && rm -rf /var/lib/apt/lists/*

# Create unprivileged sandbox user with fixed high UID/GID (1000660000).
# -l (--no-log-init) prevents useradd from creating huge sparse lastlog/faillog files.
RUN groupadd -g 1000660000 sandbox \
    && useradd -l -u 1000660000 -g 1000660000 -m -d /sandbox -s /bin/sh sandbox \
    && mkdir -p /sandbox/project /sandbox/agent \
    && chown -R sandbox:sandbox /sandbox

# Bake immutable household fixtures outside /sandbox so both UNIX permissions
# and Landlock read-only rules protect them cleanly from modification or deletion.
COPY fixtures/receipts/ /opt/home-desk/receipts/
COPY fixtures/inbox/ /opt/home-desk/messages/
COPY fixtures/refund-rules.json /opt/home-desk/refund-rules.json
COPY fixtures/ledger.initial.json /opt/home-desk/ledger.initial.json
COPY fixtures/MANIFEST.sha256 /opt/home-desk/MANIFEST.sha256

RUN chown -R root:root /opt/home-desk \
    && chmod -R a-w,a+rX /opt/home-desk

USER sandbox
WORKDIR /sandbox
