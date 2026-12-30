FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    fluxbox \
    fonts-noto-cjk \
    fonts-noto-color-emoji \
    novnc \
    socat \
    websockify \
    x11vnc \
    xvfb \
    && curl -fsSL -o /tmp/google-chrome-stable_current_amd64.deb \
        https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb \
    && apt-get install -y --no-install-recommends /tmp/google-chrome-stable_current_amd64.deb \
    && rm -f /tmp/google-chrome-stable_current_amd64.deb \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid 1000 browser \
    && useradd --uid 1000 --gid 1000 --create-home --shell /bin/bash browser \
    && mkdir -p /home/browser/.config/chromium /home/browser/.cache \
    && chown -R browser:browser /home/browser

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh

USER browser
WORKDIR /home/browser

EXPOSE 6080 9223

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
