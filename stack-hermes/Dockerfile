# Add 1Password CLI to Hermes without changing its runtime or entrypoint.
# Pin the official multi-architecture CLI image; update deliberately.
ARG HERMES_IMAGE=nousresearch/hermes-agent:latest
ARG OP_IMAGE=1password/op:2.42.0@sha256:b0d7eebcb09bdc9d5862af91533e1851c968d4f969270c906f5da8c574f87e93

FROM ${OP_IMAGE} AS onepassword
FROM ${HERMES_IMAGE} AS my-hermes

COPY --from=onepassword --chmod=0755 /usr/local/bin/op /usr/local/bin/op
RUN op --version

# OpenSCAD CLI for headless .scad -> .stl generation; adb for the phone.
# GitHub CLI from GitHub's official apt repo (Debian's package lags far
# behind). Auth is runtime-only: `gh auth login` stores its token under
# /opt/data, never in this image.
RUN install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL --retry 3 -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
        https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    && chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends openscad adb gh \
    && apt-get clean \
    && rm -r /var/lib/apt/lists/* \
    && gh --version

# Claude Code CLI for the claude-subscription-directsdk model provider.
# Every build installs the newest official native release. The ADD fetches the
# one-line release version, so Docker rebuilds the next step whenever
# Anthropic publishes a new version and reuses the cached layer otherwise.
# The binary is checked against the SHA-256 in that release's manifest.
ADD https://downloads.claude.ai/claude-code-releases/latest /tmp/claude-code-version
ARG TARGETARCH
RUN set -eu; \
    case "${TARGETARCH:-amd64}" in \
        amd64) platform=linux-x64 ;; \
        arm64) platform=linux-arm64 ;; \
        *) echo "Unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    version="$(tr -d '[:space:]' < /tmp/claude-code-version)"; \
    rm -f /tmp/claude-code-version; \
    case "$version" in \
        [0-9]*.[0-9]*.[0-9]*) ;; \
        *) echo "Unexpected Claude Code version: $version" >&2; exit 1 ;; \
    esac; \
    base="https://downloads.claude.ai/claude-code-releases/${version}"; \
    sha="$(curl -fsSL --retry 3 "${base}/manifest.json" \
        | python3 -c 'import json, sys; print(json.load(sys.stdin)["platforms"][sys.argv[1]]["checksum"])' "$platform")"; \
    curl -fsSL --retry 3 -o /usr/local/bin/claude "${base}/${platform}/claude"; \
    echo "${sha}  /usr/local/bin/claude" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/claude; \
    claude --version
# The image owns the Claude Code version: rebuild to update. Without this,
# Claude Code would update itself into the /opt/data volume, and that copy
# would shadow /usr/local/bin/claude on PATH.
ENV DISABLE_AUTOUPDATER=1

# Plannotator: one Inbox + LAN proxy per Hermes profile (http://radon:4390-4393/,
# inside the published 4380-4403 range). The supervisor script and its profile
# list live on the data volume; this only adds a supervised s6 slot that runs it
# as hermes and parks itself if the script is missing.
COPY --chmod=0755 s6/plannotator/ /etc/s6-overlay/s6-rc.d/plannotator/
RUN chmod 0644 /etc/s6-overlay/s6-rc.d/plannotator/type \
    && mkdir -p /etc/s6-overlay/s6-rc.d/plannotator/dependencies.d \
    && touch /etc/s6-overlay/s6-rc.d/plannotator/dependencies.d/base \
             /etc/s6-overlay/s6-rc.d/user/contents.d/plannotator
