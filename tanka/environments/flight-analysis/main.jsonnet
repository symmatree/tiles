local k = import 'k.libsonnet';

local APP_VARS = std.parseJson(std.extVar('ARGOCD_APP_PARAMETERS'));
local isString(v) = std.objectHas(v, 'string');
local isMap(v) = std.objectHas(v, 'map');
local APP = {
  [v.name]: v.string
  for v in std.filter(isString, APP_VARS)
} + {
  [v.name]: v.map
  for v in std.filter(isMap, APP_VARS)
};

local kPersistentVolume = k.core.v1.persistentVolume;
local kPersistentVolumeClaim = k.core.v1.persistentVolumeClaim;
local kContainer = k.core.v1.container;
local kVolumeMount = k.core.v1.volumeMount;
local kVolume = k.core.v1.volume;
local kServiceAccount = k.core.v1.serviceAccount;
local kRole = k.rbac.v1.role;
local kRoleBinding = k.rbac.v1.roleBinding;
local kPolicyRule = k.rbac.v1.policyRule;
local kSubject = k.rbac.v1.subject;

local namespace = std.parseJson(importstr 'spec.json').spec.namespace;

// NFS storage: static PV binding (same pattern as Mimir/Loki/ODM).
// The 'datasets' share is NAS-owned; we bind to a specific subpath.
local flightsPv =
  kPersistentVolume.new('flight-analysis-flights')
  + kPersistentVolume.spec.withCapacity({ storage: '2Ti' })
  + kPersistentVolume.spec.withAccessModes(['ReadWriteMany'])
  + kPersistentVolume.spec.withPersistentVolumeReclaimPolicy('Retain')
  + kPersistentVolume.spec.nfs.withServer(APP.app_settings.nfs_server)
  + kPersistentVolume.spec.nfs.withPath(APP.app_settings.datasets_nfs_path + '/flights');

local flightsPvc =
  kPersistentVolumeClaim.new('flight-analysis-flights')
  + kPersistentVolumeClaim.spec.withAccessModes(['ReadWriteMany'])
  + kPersistentVolumeClaim.spec.resources.withRequests({ storage: '2Ti' })
  + kPersistentVolumeClaim.spec.withVolumeName('flight-analysis-flights')
  + kPersistentVolumeClaim.spec.withStorageClassName('');

local serviceAccount = kServiceAccount.new('flight-analysis');

local container =
  kContainer.new('runner', image='ghcr.io/symmatree/tiles/datascience-notebook-ssh:main')
  // The runner and the notebooks it runs are coordinator's analysis/; each run takes main.
  + kContainer.withCommand([
    '/bin/sh',
    '-ec',
    'git clone --depth 1 https://github.com/symmatree/coordinator.git /workspace/coordinator\n'
    + 'exec python /workspace/coordinator/analysis/runner.py "$FLIGHT"',
  ])
  // Prod: vibration-spectrogram.ipynb peaked at 5.67 GiB on 2026-12-05-rotation-canopy (a 20-min
  // log); at a 4Gi limit it was OOM-killed, and with a 1Gi request it was scheduled onto a worker
  // with 4.75Gi allocatable, which ran out of memory itself. Test keeps the old sizes: it has no
  // lancer, and nothing on it needs more.
  + kContainer.resources.withRequests({ cpu: '500m', memory: if APP.cluster_name == 'tiles' then '6Gi' else '1Gi' })
  + kContainer.resources.withLimits({ memory: if APP.cluster_name == 'tiles' then '8Gi' else '4Gi' })
  + kContainer.withVolumeMountsMixin([
    kVolumeMount.new('flights', '/mnt/flights'),
    kVolumeMount.new('workspace', '/workspace'),
  ]);

local volumes = [
  kVolume.fromPersistentVolumeClaim('flights', flightsPvc.metadata.name),
  kVolume.fromEmptyDir('workspace'),
];

// The account the workflow's pods run as: Argo's executor writes a workflowtaskresult per step.
local workflowRole =
  kRole.new('flight-analysis')
  + kRole.withRules([
    kPolicyRule.withApiGroups(['argoproj.io'])
    + kPolicyRule.withResources(['workflowtaskresults'])
    + kPolicyRule.withVerbs(['create', 'patch']),
  ]);

local workflowRoleBinding =
  kRoleBinding.new('flight-analysis')
  + kRoleBinding.bindRole(workflowRole)
  + kRoleBinding.withSubjects([
    kSubject.withKind('ServiceAccount')
    + kSubject.withName(serviceAccount.metadata.name)
    + kSubject.withNamespace(namespace),
  ]);

// One workflow for the nightly and for a single flight: `flight` empty runs every flight, and
// `<platform>/<flight>` runs that one (coordinator docs/flight-analysis-runner.md).
local workflowTemplate = {
  apiVersion: 'argoproj.io/v1alpha1',
  kind: 'WorkflowTemplate',
  metadata: { name: 'flight-analysis' },
  spec: {
    serviceAccountName: serviceAccount.metadata.name,
    entrypoint: 'run',
    arguments: { parameters: [{ name: 'flight', value: '' }] },
    // Two runs write the same files: on 2026-12-06 a manual job alongside the nightly left two
    // time-sync notebooks empty. Every run of this template takes the one lock.
    synchronization: { mutexes: [{ name: 'flight-analysis' }] },
    // A wedged run must not hold the next night's (coordinator#193); a failed run is not
    // retried -- the next one picks up whatever the freshness check still owes.
    activeDeadlineSeconds: 72000,
    ttlStrategy: { secondsAfterCompletion: 604800 },
    volumes: volumes,
    // On lancer (128GB metal), the heavy-workload node, like the jupyterhub singleuser and odm: its
    // taint dedicated=heavy is matched by a toleration with no effect field, so it survives a change
    // of the taint's effect. Prod-only: test has no lancer and no such taint.
    [if APP.cluster_name == 'tiles' then 'tolerations']: [{ key: 'dedicated', operator: 'Equal', value: 'heavy' }],
    [if APP.cluster_name == 'tiles' then 'nodeSelector']: { 'kubernetes.io/hostname': 'lancer' },
    templates: [{
      name: 'run',
      container: container + kContainer.withEnv([{ name: 'FLIGHT', value: '{{workflow.parameters.flight}}' }]),
    }],
  },
};

local cronWorkflow = {
  apiVersion: 'argoproj.io/v1alpha1',
  kind: 'CronWorkflow',
  metadata: { name: 'flight-analysis' },
  spec: {
    schedules: ['0 4 * * *'],
    timezone: 'UTC',
    concurrencyPolicy: 'Forbid',
    // A run the controller missed by more than an hour is skipped rather than started late.
    startingDeadlineSeconds: 3600,
    successfulJobsHistoryLimit: 3,
    failedJobsHistoryLimit: 3,
    workflowSpec: { workflowTemplateRef: { name: workflowTemplate.metadata.name } },
  },
};

{
  flightsPv: flightsPv,
  flightsPvc: flightsPvc,
  serviceAccount: serviceAccount,
  workflowRole: workflowRole,
  workflowRoleBinding: workflowRoleBinding,
  workflowTemplate: workflowTemplate,
  cronWorkflow: cronWorkflow,
}
