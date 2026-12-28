# GSAT integration (reference configuration)

`deployment.yaml` here is a **reference copy**. The source of truth for the real GSAT deployment is the GSAT API repository (`ccv.cms.gsat-api/openshift/deployment.yaml`). Nothing here has been applied to a cluster.

## What it is

The GSAT API repository's `deployment.yaml` with only the `kerberos-init` and `kerberos-renewal` containers switched to the generic image `kerberos-sidecar:1.0.0` (`args: ["init"]` and `args: ["renew"]`). The inline bash scripts are replaced by the image's modes. Everything else is byte-for-byte the same, including the `gsat-api` container (smbclient and .NET), the database, Okta, API key and download settings, resources, Secret and ConfigMap references and the route.

## Kept from the existing GSAT deployment

| Item | Value |
|---|---|
| Principal | `iis_cmsgsat_dev@GOV.COTIVITI.COM` (`KRB5_PRINCIPAL`) |
| Keytab Secret and file | Secret `gsat-kerberos-keytab`, mounted at `/etc/kerberos`, file `gsat-api.keytab` (`KRB5_KEYTAB`), `defaultMode: 0440` |
| krb5.conf | ConfigMap `gsat-kerberos-config` |
| Ticket cache | in-memory `emptyDir` (16Mi) at `/var/run/kerberos`, `KRB5CCNAME=FILE:/var/run/kerberos/krb5cc` |
| Refresh / retry / failures | 14400 s / 900 s / 3, then a 3600 s sleep |

## Differences to be aware of

- `readOnlyRootFilesystem: true` on the two Kerberos containers (new hardening).
- Renewal readiness probe is `/opt/krb/healthcheck.sh` instead of `klist -s` (same check).
- The init step now also writes the cache atomically, and `kinit` has a 60 s timeout.
- The image path assumes the same ECR registry as `gsat-api`. The image has not been pushed.
- The 0600 cache needs all three containers to run as the same UID (restricted SCC). See the guide, section 14.

## Check it locally

With the GSAT repository next to this one (the tests are in the sibling `kerberos-sidecar-support` folder):

```sh
python -I ../kerberos-sidecar-support/tests/validate_gsat_integration.py
```

This compares the reference file with the GSAT repository's current `deployment.yaml` and fails if anything outside the two Kerberos containers differs. Re-run it whenever the GSAT repository changes.
