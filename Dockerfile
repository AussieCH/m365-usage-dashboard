# M365 Speicher-Dashboard als Container (z. B. Synology Container Manager).
# Baut für amd64 und arm64. PowerShell kommt als offizielles Release-Archiv,
# weil Microsofts PowerShell-Images nicht für beide Architekturen gepflegt sind.

FROM debian:bookworm-slim

ARG PWSH_VERSION=7.6.3
ARG PODE_VERSION=2.13.4
ARG TARGETARCH

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl tzdata sqlite3 \
      libicu72 libssl3 libgssapi-krb5-2 zlib1g \
 && rm -rf /var/lib/apt/lists/*

RUN case "$TARGETARCH" in \
      amd64) arch=x64 ;; \
      arm64) arch=arm64 ;; \
      *) echo "Nicht unterstützte Architektur: $TARGETARCH" >&2; exit 1 ;; \
    esac \
 && curl -fsSL -o /tmp/pwsh.tar.gz \
      "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-${arch}.tar.gz" \
 && mkdir -p /opt/microsoft/powershell \
 && tar -xzf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell \
 && chmod +x /opt/microsoft/powershell/pwsh \
 && ln -s /opt/microsoft/powershell/pwsh /usr/local/bin/pwsh \
 && rm /tmp/pwsh.tar.gz

ENV POWERSHELL_TELEMETRY_OPTOUT=1 \
    POWERSHELL_UPDATECHECK=Off \
    DOTNET_CLI_TELEMETRY_OPTOUT=1

RUN pwsh -NoProfile -Command "Set-PSRepository PSGallery -InstallationPolicy Trusted; Install-Module Pode -RequiredVersion ${PODE_VERSION} -Scope AllUsers -Force"

RUN groupadd --gid 1000 dashboard \
 && useradd --uid 1000 --gid 1000 --home-dir /tmp --no-create-home --shell /usr/sbin/nologin dashboard

WORKDIR /app
COPY server.ps1 ./
COPY src ./src
COPY public ./public
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

ENV DASHBOARD_DATA_DIR=/data \
    DASHBOARD_BIND=0.0.0.0 \
    HOME=/tmp \
    TZ=Europe/Zurich \
    PUID=1000 \
    PGID=1000

VOLUME /data
EXPOSE 8080

HEALTHCHECK --interval=1m --timeout=5s --start-period=30s \
  CMD curl -fsS http://127.0.0.1:8080/healthz || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
