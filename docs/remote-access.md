# Remote Access -- the identity-aware perimeter

How services in the cluster are reached from outside the LAN, and the security
model that gates them. The goal is BeyondCorp-style: **no packet reaches an
application without first being tied to a validated, allowlisted identity**, and
the thing doing the gating is a small, single-purpose proxy rather than the large
attack surface of the app behind it (Grafana, JupyterHub, Argo CD).

Every protected host is published to the public internet and
fronted by [oauth2-proxy](https://oauth2-proxy.github.io/oauth2-proxy/), which
challenges for Google identity and admits only an explicit email allowlist. A
request that is unauthenticated, or authenticated as the wrong identity, never
reaches the upstream.

## Two layers

Every protected app has two authentication layers:

1. **The perimeter** (oauth2-proxy) decides which packets reach the app.
2. **The app's own login** (Argo CD's, Grafana's, the Hub's) decides what you can
   do once there.

The perimeter is required. The app behind it is not internet-reachable surface
area, so a zero-day or a misconfiguration in Grafana is not an internet-facing
problem. An app's own login -- including its own Google login -- is the second
layer, not a substitute for the first. The `external-dns` WAN target belongs on
the oauth2-proxy Ingress; an app's own Ingress is never published.

This repository is public, so service configuration here is readable by anyone.

### The two layers in use

Hitting `argocd.{cluster}.symmatree.com` from outside:

1. oauth2-proxy challenges for Google and checks the email allowlist.
2. Argo CD's own login screen appears. "Log in via Google" is one click -- Google
   validated the session at step 1, so it does not re-challenge.

Step 2 is an independent login. No identity is passed from the proxy to the app.

### Direct access

The app's own login stays usable on a path that bypasses the perimeter, such as
a `kubectl port-forward`:

- the login screen is reachable, and
- a fixed credential satisfies it, without a Google token.

Google OAuth does not work over a port-forward -- the callback URL does not
resolve there. This is the path in when the OAuth callback, external-dns or the
WAN forward is broken, so apps keep a local credential rather than going
Google-only.

### Collapsing the double login

Both layers do their own Google round-trip. Having the perimeter pass identity
to the app instead (oauth2-proxy's `X-Auth-Request-Email` behind a NetworkPolicy)
is possible; that seam attracts attacks and would need care, and the payoff is
one interstitial click.

### VPNs

Two run on the UniFi, for jobs the gate does not cover:

| VPN | Purpose |
|-----|---------|
| WireGuard | GitHub Actions reaching the cluster -- `github-vpn-client` in 1Password, used by `nodes-plan-apply`, `taint-vms` and `refresh-api-versions` via [`.github/actions/wg-netns`](../.github/actions/wg-netns/action.yaml), which runs the tunnel in a network namespace so runner addresses that overlap ours cannot misroute it. Set up by hand in UniFi; see [tf/bootstrap/README.md](../tf/bootstrap/README.md). |
| UniFi Teleport | general remote access, e.g. RDP |

Both toggle from the UniFi console, so Teleport can stay off when unused.

The web services above go through the gate instead, which differs from routine
VPN use in three ways:

- **Ergonomics.** The gate is in-band on each channel: no client, no tunnel.
- **Blast radius.** A VPN session reaches everything it routes. A channel here
  reaches one service, since only published services have a door.
- **No split-horizon or routing split.** Routine VPN use means deciding which
  traffic goes through the tunnel, some of it from untrusted networks such as a
  cafe hotspot.

Services here vary in how hardened they are, which is fine on a private network.
On the public internet the gate is what is exposed: protection is oauth2-proxy's
only job, where Grafana's concerns are mostly not security.

## The pattern

Each protected app gets its own `oauth2-proxy` (a subchart dependency of the
app's chart) sitting in front of it on the shared Cilium ingress:

- oauth2-proxy is the **only** thing with an Ingress; the app's own Service is
  flipped to `ClusterIP` so it is reachable *only* through the gate. Home
  Assistant is the exception -- it is not a workload here at all; see
  [Upstreams outside the cluster](#upstreams-outside-the-cluster).
- Google OAuth + an **email allowlist** (`--authenticated-emails-file`) is the
  real gate. There is no domain rule -- the allowlist is the sole restriction.
- TLS terminates once, at the shared Cilium ingress (cert-manager `real-cert`).

Currently protected this way:

| App | Host | Gate config | Chart |
|-----|------|-------------|-------|
| Argo CD | `argocd.{cluster}.symmatree.com` | `charts/argocd/values.yaml` (`oauth2-proxy:` block) | `charts/argocd` |
| JupyterHub | `notebook.{cluster}.symmatree.com` | `charts/jupyterhub/values.yaml` (`oauth2-proxy:` block) | `charts/jupyterhub` ([README](../charts/jupyterhub/README.md)) |
| Home Assistant | `homeassistant.{cluster}.symmatree.com` (prod only) | `charts/homeassistant/values.yaml` (`oauth2-proxy:` block) | `charts/homeassistant` ([README](../charts/homeassistant/README.md)) |

Each has its own oauth2-proxy Deployment and its own 1Password item (see
[Secrets](#secrets)). The two configs are intentionally near-identical -- the
hardening lessons below were paid for once on Argo CD and copied to JupyterHub.

### The one non-oauth2-proxy door: mutual TLS

Every gate above challenges for Google, which requires a browser. The Home Assistant
companion app does not have one -- it renders its login in an Android `WebView`, and
Google has refused OAuth in embedded webviews since 2023-07-24. No oauth2-proxy
configuration fixes that.

So one host is gated by a client certificate instead: `homeassistant-tls.{cluster}.symmatree.com`
on port **8443**, terminated by [ghostunnel](https://github.com/ghostunnel/ghostunnel)
rather than oauth2-proxy, admitting only certificates from the device-identity CA whose
subject is listed in `allowedCNs`. It is still through-mode and still a small
single-purpose proxy; what differs is the credential and that it is checked during the
TLS handshake rather than over HTTP.

It is a separate WAN port because 443 belongs to the shared ingress and the two cannot
be multiplexed: ghostunnel is a single-target TCP proxy, this cluster has no `tlsroutes`
CRD, and the Cilium ingress terminates TLS so it cannot pass a raw handshake through.

The CA is deliberately not a server-trust root anywhere -- see
[charts/cert-manager](../charts/cert-manager/README.md). The phone verifies an ordinary
Let's Encrypt certificate, so nothing custom is installed on any device.

Details, including the enrolment order the app's code requires, are in
[charts/homeassistant/README.md](../charts/homeassistant/README.md).

### Upstreams outside the cluster

Home Assistant is a HA Yellow appliance at `10.0.99.9` serving HTTPS on `:8123`,
not a workload here, so there is no Service to flip to `ClusterIP`. No
`ExternalName` Service or hand-written EndpointSlice is involved either:
oauth2-proxy's `--upstream` takes a URL, so the upstream is just
`https://homeassistant.local.symmatree.com:8123`. Addressing it by the name on
the certificate `charts/static-certs` pushes to it means the upstream handshake
verifies against the real chain.

A second consequence of the upstream being off-cluster: Cilium masquerades pod
traffic leaving the cluster to the **node's** address, so Home Assistant sees the
node, never the pod. Its `trusted_proxies` is therefore the node subnet
`10.0.128.0/24`, *not* the pod CIDR that oauth2-proxy's own
`--trusted-proxy-ip` uses. Those two settings look interchangeable and are not:
`--trusted-proxy-ip` governs the inbound hop, where the Cilium ingress Envoy
SNATs into the pod CIDR, while the upstream hop is masqueraded to a node.
Measured -- a login through the gate gave `AuthSuccess` and then `400`, with HA
logging `a request from a reverse proxy was received from 10.0.128.23`
(`tiles-wk-3`). Note that this setting lives in Home Assistant's storage rather
than its YAML, since 2026.10; read the active value over its websocket API with
`{"type": "http/config"}`. An in-cluster upstream never shows this, because the traffic
never leaves and never gets masqueraded.

For an in-cluster app the `ClusterIP` flip makes through-mode structural. For
this one it is not: **the only thing preventing a direct path to `10.0.99.9` is
that no UniFi forward reaches it.** Adding one would silently undo the gate.
On the LAN the appliance stays directly reachable, as it must for ESPHome, the
Alloy scrape of its `/api/prometheus`, and the `static-certs` push -- the gate
is the internet perimeter, not a LAN perimeter.

## The access path, end to end

```
Internet client
  -> DNS: notebook.tiles.symmatree.com
          external-dns publishes a CNAME -> lhitw.symmatree.com
          (lhitw = the UniFi/Cloudflare dynamic-DNS record tracking the WAN IP)
  -> WAN IP :443
          UniFi port-forward (tf/nodes/port-forwards.tf), PROD ONLY
  -> 10.0.130.1
          the shared Cilium ingress VIP (ingress_lb_ip, pinned in the
          10.0.130.0/24 LB pool; see charts/cilium-config)
  -> Cilium ingress (Envoy)
          TLS terminates here (cert-manager real-cert); Envoy SNATs the client
          into the pod CIDR 10.0.144.0/20
  -> oauth2-proxy (Deployment <app>-oauth2-proxy)
          Google auth + email allowlist -- the gate
  -> upstream app Service (ClusterIP: proxy-public / argocd-server)
```

There is **no split-horizon DNS and no on-LAN bypass.** A published host is a
single CNAME to `lhitw` for every client, so a browser on the house LAN resolves
the WAN address and hairpins back in through the UniFi forward, arriving at the
same gate as a client on the internet. Network position confers nothing -- that
is the BeyondCorp property, not an accident of the DNS setup. Verified from a
pod: `argocd` and `notebook` both answer `CNAME lhitw.symmatree.com` and nothing
else.

Two consequences follow:

- **An on-LAN test is a near-complete test.** It exercises the published record,
  the UniFi forward, the ingress and the gate. Only the off-net client path
  itself goes untested.
- **A host is unreachable on the LAN whenever the WAN plumbing is broken** --
  including while the WAN address has changed and `lhitw` has not caught up.
  [Direct access](#direct-access) is the way in when that happens.

### The WAN exposure switch

Exposure is one annotation on the oauth2-proxy Ingress:

```yaml
external-dns.kubernetes.io/target: lhitw.symmatree.com
```

- **With** it: external-dns publishes the host as a CNAME to `lhitw` (the WAN
  record), so external clients resolve it and reach the UniFi 443 forward.
- **Without** it: external-dns publishes the host at the internal ingress VIP --
  reachable on-LAN only. This is the safe, testable-first state.

The prefix is load-bearing, because "without it" and "with it but unreadable"
are the same state. external-dns reads only the prefix given by
`--annotation-prefix`, which defaults to `external-dns.kubernetes.io/` since
v0.22.0; the older `external-dns.alpha.kubernetes.io/` needs
`--enable-legacy-annotation-prefix`. An annotation on a prefix external-dns is
not reading does not fail loudly -- it is simply absent from the desired state,
and the host falls back to the internal ingress VIP. `charts/external-dns`
carries the legacy flag while the live objects finish moving to the new prefix.

external-dns runs `policy: sync` (not `upsert-only`) specifically so the A ->
CNAME record-type flip on the WAN cutover succeeds (upsert-only cannot change a
record's type). It only touches records it owns (txt registry, `txtOwnerId =
cluster`), so it will not clobber the hand-managed `lhitw` record. The same
property makes a disappearing annotation destructive rather than inert: a
`hostname` annotation external-dns stops reading takes its record with it.

The **test cluster has no front door**: `tf/nodes/prod.tfvars` sets
`ingress_lb_ip = "10.0.130.1"`, but test leaves `ingress_lb_ip` empty, so neither
the pinned ingress VIP nor the UniFi 443 port-forward exists there. `tiles-test`
hosts are LAN-only regardless of the annotation.

## Configuration gotchas

These are the traps that make an auth perimeter *look* like it works while
silently letting the wrong people in (or 404ing legitimate ones). Every one cost
a debugging session on Argo CD (refs #593-#604); they are baked into both
`values.yaml` files with inline comments.

| Gotcha | Rule | Why (failure mode) |
|--------|------|--------------------|
| Placeholder secret collision (#600) | Set `config.existingSecret` to the 1Password-backed Secret | Without it the chart renders its *own* Secret full of `XXXXXXX`; Argo self-heal races it and sends `client_id=XXXXXXX` to Google -- the authorize step is rejected and no callback returns. |
| Ingress path match (#601) | `ingress.pathType: Prefix` | Cilium + the chart-default `ImplementationSpecific` matches only the exact `/`, so `/oauth2/callback` and the whole app 404 at Envoy before reaching the proxy. |
| `--email-domain` (#602) | Do **not** set it | Email validation is OR, not AND: `--email-domain=*` is allowAll, so every Google account passes and the allowlist is never consulted. |
| `email_domains` in configFile (#603) | Override the chart default to drop the `[ "*" ]` | Same allowAll wildcard, hiding in the config file instead of a flag. Dropping only the flag is not enough. |
| Trusted proxies (#604) | `--trusted-proxy-ip=10.0.144.0/20` (pod CIDR) | With `--reverse-proxy` and no restriction, `X-Forwarded-*` is trusted from `0.0.0.0/0`. The Cilium ingress Envoy SNATs into the pod CIDR, so trusting *that* covers every legitimate ingress source and excludes external clients. Node IPs are heterogeneous, so the pod CIDR -- not node subnets -- is the boundary. |
| Cookie secret encoding | `openssl rand -base64 32 \| tr -- '+/' '-_'` (URL-safe) | oauth2-proxy decodes the cookie secret with `base64.RawURLEncoding`; standard-base64 `+`/`/` fails to decode and it falls back to the raw 44-byte string -> not a valid AES key length -> the pod fails to start. |
| Image version | Leave `image.tag` unset; the chart's `appVersion` picks the image, and Renovate (`docs/renovate.md`) opens the chart bumps | This is the internet-facing auth gate, so it tracks upstream security fixes. A `tag` override stays at its value when a newer chart moves the default past it. |

## App-of-apps propagation gotcha

This cluster is app-of-apps: a parent Argo Application (`argocd-applications`)
writes each child Application's `valuesObject`, including the per-cluster host.
After a tag move, the child app can sync the **new chart** before the parent has
written the **new valuesObject** -- so for a wave the oauth2-proxy Ingress renders
with the chart-default `notebook.placeholder.symmatree.com` host (and its cert
cannot issue). This is normal mid-propagation, not a bug: once the parent syncs,
the child re-renders with the real host and the cert issues. If it stays on
`placeholder`, the parent app is stuck -- check `argocd-applications` health, not
the child. See [config-propagation.md](config-propagation.md) and
[environment-strategy.md](environment-strategy.md) (reconcile timing / tag-based
deploys).

## Secrets

Each app has a 1Password item (in the per-cluster `tiles-secrets` vault) that
backs the oauth2-proxy `existingSecret`, with keys **exactly**
`client-id` / `client-secret` / `cookie-secret`:

- `client-id` / `client-secret`: **reuse the app's existing Google OAuth client**
  (the same one the app uses for its own login), and add the redirect URI
  `https://{host}/oauth2/callback` to it. Reusing the client avoids a second
  consent screen and a second app identity to verify/revoke.
- `cookie-secret`: a fresh 32-byte URL-safe value (see the encoding gotcha above).
  It is oauth2-proxy's session-cookie key only -- unrelated to Google;
  regenerating it just logs everyone out.

See [secrets.md](secrets.md) for the vault layout, and the per-app README for the
exact item name (e.g. `jupyterhub-oauth2-proxy`).

## Verifying the gate

The security boundary is provable from the oauth2-proxy logs -- read them rather
than trusting that a challenge appeared:

```bash
kubectl -n <namespace> logs -l app=oauth2-proxy --since=30m \
  | grep -iE "AuthSuccess|AuthFailure|Access Denied"
```

The full truth table (verified live for JupyterHub, 2026-07-24):

| Who | Expected | Log signal |
|-----|----------|------------|
| Allowlisted email | admitted, proxied upstream | `[AuthSuccess] Authenticated via OAuth2: ...email:<you>` then `200` to the app |
| Valid Google account, **not** allowlisted | **403** | `[AuthFailure] Invalid authentication via OAuth2: unauthorized` + `403` on `/oauth2/callback` |
| No auth (e.g. an internet scanner) | denied | `No valid authentication in request. Access Denied.` (`302`/`403`) |

The third row shows up unprompted in the logs -- the host is on the public
internet, so background scanners hit it constantly and bounce off. That is the
gate failing closed against real traffic.

## What the gate does NOT cover

- **JupyterHub SSH is a separate door.** `notebook-ssh.{cluster}.symmatree.com:22`
  is a `type: LoadBalancer` straight to the singleuser pod, gated by SSH public
  key (`authorized_keys`), entirely outside oauth2-proxy. It is LAN-only (no
  external-dns WAN target) and is intended to stay that way; the only WAN path to
  a shell is indirectly through the Jupyter UI terminal, which *is* behind the
  gate. See [charts/jupyterhub/README.md](../charts/jupyterhub/README.md).
- **Double login.** The perimeter and the app each do their own Google
  round-trip; sharing the OAuth client makes the inner one a near-silent
  redirect. See [Two layers](#two-layers).
- **The Home Assistant companion app**, which cannot complete a Google challenge
  in its `WebView` and so is gated by a client certificate on a separate host and
  port instead. See [mutual TLS](#the-one-non-oauth2-proxy-door-mutual-tls).

## See also

- [charts/jupyterhub/README.md](../charts/jupyterhub/README.md) -- JupyterHub's
  specific integration (double-Google flow, websockets, the separate SSH door).
- `charts/argocd/values.yaml` -- the reference oauth2-proxy config with inline
  rationale for every flag.
- [cluster-network.md](cluster-network.md) -- ingress, LB pools, pod CIDR.
- [secrets.md](secrets.md) -- 1Password vault layout.
- [config-propagation.md](config-propagation.md) / [environment-strategy.md](environment-strategy.md)
  -- app-of-apps values flow and tag-based deploy timing.
