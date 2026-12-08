# ArgoCD Applications

## Overview

The `argocd-applications` chart implements the [ArgoCD app-of-apps pattern](https://argo-cd.readthedocs.io/en/stable/operator-manual/cluster-bootstrapping/#app-of-apps-pattern), serving as the root application that manages all other Application resources in the cluster. It propagates configuration values from Terraform to all downstream applications, providing a single point of configuration for environment-specific values.

**Installed by:** [`charts/argocd-applications-installer`](../argocd-applications-installer), a one-resource chart Terraform applies. It renders the `argocd-applications` Application, which points back at *this* chart. See [Configuration propagation](../../docs/config-propagation.md#how-values-reach-the-charts).

## Architecture

The chart uses a Helm-based approach where:

- **Root Application** ([`charts/argocd-applications-installer`](../argocd-applications-installer)): Defines the `argocd-applications` Application resource itself, which references this Helm chart
- **Templates Directory** (`templates/`): Contains Application resource templates for all components, either:
  - Symlinked from individual chart directories (e.g., `argocd-application.yaml` from `charts/argocd/application.yaml`)
  - Defined directly in templates (e.g., `alloy-application.yaml`, `grafana-application.yaml`)
- **Values Propagation**: The main Application's `valuesObject` contains the union of all values needed by downstream applications, which are then templated into each component's Application resource

## Configuration

### Key Configuration Values

The main Application's `valuesObject` contains all values needed by downstream applications:

- `targetRevision`: Git branch/tag to track for all applications
- `cluster_name`: Cluster identifier used for domains, namespaces, and resource naming
- `vault_name`: 1Password vault name for secret management
- `pod_cidr`: Pod network CIDR (used by some networking components)
- `external_ip_cidr`: External IP CIDR range (used by Cilium)
- `project_id`: Google Cloud project ID
- `seed_project_id`: Seed project ID (for multi-project setups)
- `cluster_nfs_path`: NFS path for cluster storage (Loki, Mimir)
- `datasets_nfs_path`: NFS path for datasets (ODM)
- `nfs_server`: NFS server hostname/IP

### Environment-Specific Settings

All values are cluster-specific and set during bootstrap. The chart itself uses placeholder values in `values.yaml` for:

- Helm requirement (Helm 4.0.0+ requires at least an empty `values.yaml`)
- Documentation of expected value structure
- Rendered YAML generation for debugging and PR review

### Dependencies

- **[ArgoCD](../argocd/README.md)**: Must be installed before this chart can manage applications. Terraform orders that: Cilium, then Argo CD, then the root Application (see **Bootstrap** above)

## Terraform Integration

N/A - This chart receives values from Terraform outputs via the bootstrap process, but does not have direct Terraform integration.

## Application Manifest

- **Root Application**: [`charts/argocd-applications-installer`](../argocd-applications-installer) - installed by Terraform (`tf/nodes/k8s-argocd.tf`), values from `module.cluster.app_of_apps_values`
- **Helm Chart**: Uses the `charts/argocd-applications` directory as a Helm chart
- **Values**: [`values.yaml`](values.yaml) - Contains placeholder values for documentation and rendering
- **Templates**: [`templates/`](templates/) - Contains Application resource templates for all components
- **Namespace**: `argocd` (where the main Application resource is created)

## Access & Endpoints

N/A - This is a management component with no user-facing endpoints. View managed applications in the ArgoCD UI.

## Monitoring & Observability

### Metrics

N/A - This chart only creates Application resources; it does not run any pods or expose metrics.

### Dashboards

N/A - No dashboards specific to this component.

### Logs

View the main Application resource status:

```bash
# Check main Application status
kubectl get application argocd-applications -n argocd

# View all managed applications
kubectl get application -n argocd

# View Application details
kubectl describe application argocd-applications -n argocd
```

## Root Application

The `argocd-applications` Application is rendered by
[`charts/argocd-applications-installer`](../argocd-applications-installer) and
applied by Terraform (`tf/nodes/k8s-argocd.tf`) after the Argo CD release. Argo
CD then syncs it, which renders the child Applications in this chart.

## Troubleshooting

### Common Issues

**Applications not being created:**

- Verify the main Application is synced: `kubectl get application argocd-applications -n argocd`
- Check Application sync status: `kubectl describe application argocd-applications -n argocd`
- Verify ArgoCD can access the Git repository
- Check ArgoCD application controller logs: `kubectl logs -n argocd -l app.kubernetes.io/name=argocd-application-controller`

**Template values not resolving:**

- Verify values are passed correctly in the installer's `valuesObject`
- Check that template files use `{{ .Values.* }}` syntax correctly
- Review rendered output: `helm template argocd-applications charts/argocd-applications --set cluster_name=test ...`

**Component applications failing to sync:**

- Check individual Application resources: `kubectl get application -n argocd`
- Verify component Application resources have correct `valuesObject` blocks
- Check that required values are present in the main Application's `valuesObject`

### Health Checks

- Verify main Application is synced: `kubectl get application argocd-applications -n argocd` (should show `Synced` and `Healthy`)
- Check all managed applications: `kubectl get application -n argocd` (all should show appropriate sync status)

## Maintenance

### Update Procedures

To add a new component:

1. Create or symlink the component's `application.yaml` in `templates/`
2. Add any required values to `charts/argocd-applications-installer` (`values.yaml` and the template's `valuesObject`) if not already present
3. Add placeholder values to `values.yaml` for documentation
4. Update bootstrap workflow if new values need to be passed from Terraform
5. Commit and let ArgoCD sync the changes

To update existing components:

- Modify the component's Application template in `templates/`
- ArgoCD will automatically sync changes when committed to Git

### Backup Requirements

All configuration is defined as code in Git. The Application resources can be recreated from the repository. No backups needed.

### Known Limitations

- Template files must use Helm template syntax (`{{ .Values.* }}`) to reference parent chart values
- Values cannot be constructed in `values.yaml` (templates aren't expanded there) - use `valuesObject` in Application resources instead
- Adding new values requires updates in multiple places: `module.cluster.app_of_apps_values`, `charts/argocd-applications-installer`, and potentially component templates

## Template Structure

### Symlinked Templates

Some Application resources are symlinked from their component chart directories:

- `argocd-application.yaml` → `charts/argocd/application.yaml`
- `cilium-application.yaml` → `charts/cilium/application.yaml`
- `cert-manager-application.yaml` → `charts/cert-manager/application.yaml`
- etc.

This allows components to define their own Application resources while still receiving values from the parent chart.

### Direct Templates

Some Application resources are defined directly in `templates/`:

- `alloy-application.yaml`
- `grafana-application.yaml`
- `loki-application.yaml`
- `mimir-application.helm.yaml`
- Mixin applications (argocd-mixin, cilium-mixin, etc.)
- Tanka-based applications (apprise, odm)

These are typically components that don't have their own chart directory or use different deployment methods (Tanka, direct Helm charts from external repos).

### Deleting an Application deletes its resources

Every Application here carries the cascade finalizer:

```yaml
metadata:
  name: example
  finalizers:
    - resources-finalizer.argocd.argoproj.io
```

So deleting the Application, or removing its template so that `argocd-applications`
prunes it, deletes the live resources it manages. Without the finalizer they would
stay in the cluster unmanaged. A new Application template needs the same two lines.

The exceptions are `argocd` and `cilium`. Terraform installs them (`helm_release` in
`tf/nodes/`), and Argo CD only watches them, so deleting their Application must not
delete them. The root `argocd-applications` Application
(`charts/argocd-applications-installer`) is also Terraform's and has no finalizer:
deleting it leaves the child Applications in place.

Durable data is on PVs with `reclaimPolicy: Retain` (see
[`docs/nfs-storage-architecture.md`](../../docs/nfs-storage-architecture.md)) and
survives a cascade. A PVC the Application itself creates on a `Delete`-policy class
(`local-path`, `cluster-nfs`) does not.

## Value Propagation Details

See [`docs/config-propagation.md`](../../docs/config-propagation.md) for detailed documentation on how values flow from Terraform through bootstrap to individual applications.
