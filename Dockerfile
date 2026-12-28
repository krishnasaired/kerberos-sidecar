# Generic, lightweight Kerberos sidecar/init image.
# Contains only MIT Kerberos client tools (kinit, klist) and the helper scripts.
# No credentials, keytabs, krb5.conf, application code, .NET or smbclient.
#
# Base image is pinned by digest (resolved 2026-12-22). To update, pull the tag again and
# replace the digest, or override with --build-arg BASE_IMAGE=...
ARG BASE_IMAGE=debian:bookworm-slim@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c
FROM ${BASE_IMAGE}

LABEL org.opencontainers.image.title="kerberos-sidecar" \
      org.opencontainers.image.description="Generic Kerberos init/renewal sidecar for OpenShift" \
      org.opencontainers.image.version="1.0.0"

# krb5-user provides kinit/klist; coreutils (timeout, mktemp) and dash are already in the base.
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends krb5-user \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt/* /var/log/apt /var/log/dpkg.log \
              /usr/share/doc /usr/share/man /usr/share/info /usr/share/lintian \
    && mkdir -p /opt/krb /var/run/kerberos \
    # OpenShift runs with an arbitrary UID in group 0: group needs the same access as the owner.
    && chgrp 0 /var/run/kerberos \
    && chmod 0770 /var/run/kerberos

COPY --chmod=0555 scripts/entrypoint.sh scripts/healthcheck.sh scripts/krb-lib.sh /opt/krb/

ENV KRB5CCNAME=FILE:/var/run/kerberos/krb5cc \
    KRB5_KEYTAB=/etc/kerberos/krb5.keytab \
    KRB5_RENEW_INTERVAL_SECONDS=14400 \
    KRB5_RETRY_INTERVAL_SECONDS=900 \
    KRB5_MAX_FAILURES=3 \
    KRB5_CACHE_MODE=0600 \
    HOME=/tmp

# Numeric non-root user; OpenShift's restricted SCC overrides the UID at runtime.
USER 1001

ENTRYPOINT ["/opt/krb/entrypoint.sh"]
CMD ["renew"]
