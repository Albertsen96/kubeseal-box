FROM alpine:3.20

ARG TARGETARCH
ARG KUBESEAL_VERSION=0.38.4
ARG YQ_VERSION=4.44.3

LABEL org.opencontainers.image.title="kubeseal-box" \
      org.opencontainers.image.description="Declarative, dockerized kubeseal - seal a whole manifest of Kubernetes secrets without installing anything." \
      org.opencontainers.image.source="https://github.com/Albertsen96/kubeseal-box" \
      org.opencontainers.image.licenses="MIT"

RUN apk add --no-cache bash curl tar openssl

RUN curl -fsSL -o /tmp/kubeseal.tar.gz https://github.com/bitnami-labs/sealed-secrets/releases/download/v${KUBESEAL_VERSION}/kubeseal-${KUBESEAL_VERSION}-linux-${TARGETARCH}.tar.gz \
  && tar -xzf /tmp/kubeseal.tar.gz -C /usr/local/bin kubeseal \
  && rm /tmp/kubeseal.tar.gz

RUN curl -fsSL -o /usr/local/bin/yq https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_${TARGETARCH} \
  && chmod +x /usr/local/bin/yq

COPY image/entrypoint.sh /usr/local/bin/kubeseal-box
RUN chmod +x /usr/local/bin/kubeseal-box

# The workspace (your repo) is mounted here; every path in the manifest is relative to it.
WORKDIR /workspace

ENTRYPOINT ["kubeseal-box"]
