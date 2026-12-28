# kerberos-sidecar

A generic, lightweight Kerberos init/renewal container for OpenShift workloads. It is based on `debian:bookworm-slim` and contains only `krb5-user` (`kinit`, `klist`) and three shell scripts. It has no .NET runtime, no `smbclient`, no credentials and no environment-specific values.

Image tag for the first release: `kerberos-sidecar:1.0.0`.

## Layout

```
kerberos-sidecar/
├── Dockerfile
├── .dockerignore              # deny-all, allows only the three scripts; blocks keytabs/keys
├── .gitignore                 # keytabs, keys, ccaches, .env
├── README.md
├── scripts/
│   ├── entrypoint.sh          # modes: init | renew | check
│   ├── krb-lib.sh             # validation, atomic refresh, signal helpers
│   └── healthcheck.sh         # probe wrapper (= entrypoint.sh check)
├── templates/
│   ├── deployment-template.yaml # init + sidecar + app wiring (placeholders)
│   └── krb5-configmap.yaml      # krb5.conf template (placeholders)
├── integrations/
│   └── gsat/                  # reference configuration; the GSAT repo is the source of truth
│       ├── deployment.yaml
│       └── README.md
```

Tests, evidence (screenshots and logs) and the implementation guide with its generator are kept **outside** this repository, in the sibling folder `kerberos-sidecar-support/` (see its README). They are never part of the image or the repository.

## Modes

| Mode | Use | Behaviour |
|---|---|---|
| `init` | init container | One fresh `kinit -kt`, validated with `klist -s`, then exit 0. Exits non-zero on failure, so the pod does not start. |
| `renew` (default) | sidecar | Loop: fresh keytab `kinit` every 4 h. On failure, retry every 15 min. After 3 consecutive failures it logs that it is suspended and stays alive, with the last good cache untouched. |
| `check` | readiness probe | Exit 0 only if the cache is readable and `klist -s` reports an unexpired ticket. Needs only `KRB5CCNAME`. |

Every refresh runs `kinit` into a temp file in the cache directory, runs `klist -s` on it, applies `KRB5_CACHE_MODE`, then `mv -f`s it over the live cache. The rename is atomic, so the application never sees a partial cache. A failed refresh never replaces a good cache. `SIGTERM` and `SIGINT` interrupt sleeps immediately, clean up the temp file and exit 0.

## Configuration

| Variable | Default | Notes |
|---|---|---|
| `KRB5_PRINCIPAL` | required | `user`, `user@REALM` or `service/host@REALM`. Allow-list validated. |
| `KRB5_REALM` | unset | Appended only when the principal has no `@`. Otherwise `krb5.conf` `default_realm` applies. |
| `KRB5_KEYTAB` | `/etc/kerberos/krb5.keytab` | Path of the Secret mount. |
| `KRB5CCNAME` | `FILE:/var/run/kerberos/krb5cc` | Only `FILE:` or an absolute path (needed for atomic rename). |
| `KRB5_RENEW_INTERVAL_SECONDS` | `14400` | Four hours. |
| `KRB5_RETRY_INTERVAL_SECONDS` | `900` | Fifteen minutes. |
| `KRB5_MAX_FAILURES` | `3` | Consecutive failures before suspension. |
| `KRB5_SUSPENDED_SLEEP_SECONDS` | `3600` | Wake interval while suspended. Only matters for signal responsiveness. |
| `KRB5_KINIT_TIMEOUT_SECONDS` | `60` | Hard limit per `kinit`, so a hung KDC cannot block the loop. |
| `KRB5_CACHE_MODE` | `0600` | `0600`, `0640` or `0660` only. Never world-accessible. |

`krb5.conf` comes from a ConfigMap, so realm and KDC settings are not baked into the image.

## Security model

- **No credentials in the image.** The keytab is mounted only from an OpenShift Secret (`defaultMode: 0440`). `.dockerignore` is deny-by-default and blocks `*.keytab`, keys and `krb5cc*`. `tests/check_repo.py` checks that no keytab or key file is in the project and that only the three scripts can enter the image.
- **Restricted SCC.** There is no `runAsUser` or `fsGroup` in the manifests. OpenShift assigns an arbitrary UID in group 0 and an `fsGroup`. The image has `USER 1001`, `/var/run/kerberos` is `0770` group 0, and the keytab is group-readable through the `fsGroup`.
- **Shared cache permissions.** Containers in one pod share the same UID, so the default `0600` cache works for the init, renewal and app containers. If your app container is forced to a different UID, set `KRB5_CACHE_MODE=0640`. The shared group comes from the `fsGroup`, which also applies to the `emptyDir`.
- **Hardening in the templates.** Capabilities are dropped, privilege escalation is disabled, the sidecar and init container use `readOnlyRootFilesystem`, and the seccomp profile is `RuntimeDefault`.
- **Input handling.** Principal, realm, paths, integers and cache mode are validated with allow-lists before use. Leading `-`, multiple `@`, shell metacharacters and newlines are rejected. Scripts never print keytab contents and never use `set -x`.
- **Failure handling.** Misconfiguration fails fast with a clear message. A KDC failure keeps the previous cache. After suspension the readiness probe turns the sidecar not-ready once the ticket expires.

## Local testing

The checks live in `../kerberos-sidecar-support/tests/` and work from any folder. They need only Python 3 with PyYAML (no KDC, no Docker, no cluster):

```sh
python -I ../kerberos-sidecar-support/tests/check_repo.py                 # YAML syntax, image-context exclusion, no credentials, no stale references
python -I ../kerberos-sidecar-support/tests/validate_gsat_integration.py  # needs the GSAT repository next to this one
```

## Integrations

`integrations/<app>/` holds a reference deployment for one application. The application's own repository stays the source of truth. Currently: `integrations/gsat/`. Use `templates/` to start a new one.

## OpenShift integration

1. Push the image to your registry (when approved), and note the full image reference.
2. Create the keytab Secret out-of-band. Never commit it:
   ```sh
   oc create secret generic app-kerberos-keytab --from-file=keytab=/secure/path/svc.keytab -n <namespace>
   ```
3. Apply the ConfigMap from `templates/krb5-configmap.yaml` with your realm, using `oc apply -n <namespace>`.
4. Copy the init container, renewal sidecar and volumes from `templates/deployment-template.yaml` into your Deployment. Set the image, `KRB5_PRINCIPAL`, the Secret name and key, and the ConfigMap name. Leave `runAsUser` and `fsGroup` unset.
5. Make sure the app container sets `KRB5CCNAME=FILE:/var/run/kerberos/krb5cc` and mounts `krb5.conf` and the cache volume. It does not need the keytab.
6. Verify:
   ```sh
   oc logs deploy/<app> -c kerberos-init
   oc logs deploy/<app> -c kerberos-renewal
   oc exec deploy/<app> -c kerberos-renewal -- klist
   oc get pod -l app=<app> -o jsonpath='{.items[0].spec.containers[*].securityContext}'
   ```
7. Check that the pod is Ready, and that the app container can use the ticket (for example, `klist` if present).

Troubleshooting:
- "keytab ... not readable": the Secret `defaultMode` isn't `0440`, or the pod has no `fsGroup`. Check the SCC (`restricted-v2`).
- "cache directory not writable": the shared `emptyDir` is not mounted in that container.
- "Refresh suspended": check KDC reachability, keytab validity (for example, after a password change) and the principal name. Restart the pod after fixing.
- Debug a failing probe with `oc exec ... -- /opt/krb/entrypoint.sh check`.

## Adopting this in an existing app

An application that currently runs inline `kinit` scripts in its own image only needs to swap the init container and sidecar `image:` for this one. Replace the inline scripts with `args: ["init"]` and `["renew"]`, move the principal into `KRB5_PRINCIPAL`, and point `KRB5_KEYTAB` at the existing Secret mount (or use `items` to rename the file to `krb5.keytab`). The app container itself does not change.
