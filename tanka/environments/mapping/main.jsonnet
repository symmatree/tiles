local k = import 'k.libsonnet';
local op = import 'op.libsonnet';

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
local kServiceAccount = k.core.v1.serviceAccount;
local kRole = k.rbac.v1.role;
local kRoleBinding = k.rbac.v1.roleBinding;
local kPolicyRule = k.rbac.v1.policyRule;
local kSubject = k.rbac.v1.subject;

local name = 'mapping';
local namespace = std.parseJson(importstr 'spec.json').spec.namespace;

// Analysis code runs in the notebook image (coordinator docs/ci.md), so render and score do too.
// Pulled on every pod: :main moves, and a node keeps whichever :main it pulled first.
local notebookImage = 'ghcr.io/symmatree/tiles/datascience-notebook-ssh:main';
local odmImage = 'opendronemap/odm:3.6.2';
local coordinatorRepo = 'https://github.com/symmatree/coordinator.git';

// The datasets share's mapping-sim/, mounted at /data. renders/<render>/ is a rendered capture,
// written once (images/, geo.txt, truth.json, manifest.json, README.md); runs/<run>/ is one
// processing of a render: ODM's project, run.json and score.json.
local runsPv =
  kPersistentVolume.new('mapping-runs')
  + kPersistentVolume.spec.withCapacity({ storage: '2Ti' })
  + kPersistentVolume.spec.withAccessModes(['ReadWriteMany'])
  + kPersistentVolume.spec.withPersistentVolumeReclaimPolicy('Retain')
  + kPersistentVolume.spec.nfs.withServer(APP.app_settings.nfs_server)
  + kPersistentVolume.spec.nfs.withPath(APP.app_settings.datasets_nfs_path + '/mapping-sim');

local runsPvc =
  kPersistentVolumeClaim.new('mapping-runs')
  + kPersistentVolumeClaim.spec.withAccessModes(['ReadWriteMany'])
  + kPersistentVolumeClaim.spec.resources.withRequests({ storage: '2Ti' })
  + kPersistentVolumeClaim.spec.withVolumeName(runsPv.metadata.name)
  + kPersistentVolumeClaim.spec.withStorageClassName('');

// The datasets share's imagesets/, read-only: flown captures that a run can take its images from.
local imagesetsPv =
  kPersistentVolume.new('mapping-imagesets')
  + kPersistentVolume.spec.withCapacity({ storage: '2Ti' })
  + kPersistentVolume.spec.withAccessModes(['ReadOnlyMany'])
  + kPersistentVolume.spec.withPersistentVolumeReclaimPolicy('Retain')
  + kPersistentVolume.spec.nfs.withServer(APP.app_settings.nfs_server)
  + kPersistentVolume.spec.nfs.withPath(APP.app_settings.datasets_nfs_path + '/imagesets')
  + kPersistentVolume.spec.nfs.withReadOnly(true);

local imagesetsPvc =
  kPersistentVolumeClaim.new('mapping-imagesets')
  + kPersistentVolumeClaim.spec.withAccessModes(['ReadOnlyMany'])
  + kPersistentVolumeClaim.spec.resources.withRequests({ storage: '2Ti' })
  + kPersistentVolumeClaim.spec.withVolumeName(imagesetsPv.metadata.name)
  + kPersistentVolumeClaim.spec.withStorageClassName('');

// The datasets share's flights/, read-only: a flight's collected and extracted data, whose campod
// stills a run can take, with the flight's derived/ time-sync map for their priors.
local flightsPv =
  kPersistentVolume.new('mapping-flights')
  + kPersistentVolume.spec.withCapacity({ storage: '2Ti' })
  + kPersistentVolume.spec.withAccessModes(['ReadOnlyMany'])
  + kPersistentVolume.spec.withPersistentVolumeReclaimPolicy('Retain')
  + kPersistentVolume.spec.nfs.withServer(APP.app_settings.nfs_server)
  + kPersistentVolume.spec.nfs.withPath(APP.app_settings.datasets_nfs_path + '/flights')
  + kPersistentVolume.spec.nfs.withReadOnly(true);

local flightsPvc =
  kPersistentVolumeClaim.new('mapping-flights')
  + kPersistentVolumeClaim.spec.withAccessModes(['ReadOnlyMany'])
  + kPersistentVolumeClaim.spec.resources.withRequests({ storage: '2Ti' })
  + kPersistentVolumeClaim.spec.withVolumeName(flightsPv.metadata.name)
  + kPersistentVolumeClaim.spec.withStorageClassName('');

// The account the workflow's pods run as: Argo's executor writes a workflowtaskresult per step.
local serviceAccount = kServiceAccount.new(name);

local workflowRole =
  kRole.new(name)
  + kRole.withRules([
    kPolicyRule.withApiGroups(['argoproj.io'])
    + kPolicyRule.withResources(['workflowtaskresults'])
    + kPolicyRule.withVerbs(['create', 'patch']),
    // The exit handler's run record reads the workflow it belongs to.
    kPolicyRule.withApiGroups(['argoproj.io'])
    + kPolicyRule.withResources(['workflows'])
    + kPolicyRule.withVerbs(['get']),
  ]);

local workflowRoleBinding =
  kRoleBinding.new(name)
  + kRoleBinding.bindRole(workflowRole)
  + kRoleBinding.withSubjects([
    kSubject.withKind('ServiceAccount')
    + kSubject.withName(serviceAccount.metadata.name)
    + kSubject.withNamespace(namespace),
  ]);

local dataMount = { name: 'data', mountPath: '/data' };

// Clone coordinator at the requested ref into the pod and record which commit that was.
local cloneScript = |||
  set -euo pipefail
  git clone --quiet --depth 1 --branch '{{inputs.parameters.revision}}' %s /tmp/coordinator
  sha=$(git -C /tmp/coordinator rev-parse HEAD)
||| % coordinatorRepo;

// Rendering and ODM, like the rest of the heavy work, belong on lancer (see the odm environment).
local onLancer = {
  nodeSelector: { 'kubernetes.io/hostname': 'lancer' },
  tolerations: [{ key: 'dedicated', operator: 'Equal', value: 'heavy' }],
};

local inputs(names) = { inputs: { parameters: [{ name: n } for n in names] } };

// Writes renders/<render>/ and fails if it already exists: a render is kept as written, since any
// number of runs may read it. render.py writes its own manifest.json and README.md.
local renderTemplate = onLancer + inputs(['render', 'config', 'revision', 'render-args']) {
  name: 'render',
  script: {
    image: notebookImage,
    imagePullPolicy: 'Always',
    command: ['bash'],
    // 16 single-threaded render processes, about 430 MB each at full resolution;
    // render-args comes after --jobs so it can override it.
    env: [{ name: 'OMP_NUM_THREADS', value: '1' }, { name: 'OPENBLAS_NUM_THREADS', value: '1' }],
    source: cloneScript + |||
      mkdir -p /data/renders
      mkdir '/data/renders/{{inputs.parameters.render}}'
      cd /tmp/coordinator
      python3 -m mapping.sim.render '{{inputs.parameters.config}}' \
        '/data/renders/{{inputs.parameters.render}}' --jobs 16 {{inputs.parameters.render-args}}
    |||,
    resources: { requests: { cpu: '16', memory: '10Gi' }, limits: { memory: '16Gi' } },
    volumeMounts: [dataMount],
  },
};

// OpenMVS densifies by tiles. ODM 3.6.2 (stages/openmvs.py) first runs DensifyPointCloud on
// scene.mvs in one pass, which estimates and fuses every depth map in one process, and goes to its
// tiled path when that exits 137. The wrapper answers that call with 137 at once; the tiled path's
// calls (--fusion-mode 1 estimates the depth maps, --sub-scene-area splits the scene, one fusion
// per scene_NNNN.mvs) run as ODM makes them, except that each sub-scene's fusion keeps every point
// it fuses: cropped to its ROI, every sub-scene kept none (mapping-sim-tiled-rqf8h).
local densifyWrapper = |||
  bin=/code/SuperBuild/install/bin
  mv "$bin/DensifyPointCloud" "$bin/DensifyPointCloud.real"
  cat > "$bin/DensifyPointCloud" <<'WRAP'
  #!/bin/bash
  args=" $* "
  case "$args" in
    *" --fusion-mode 1 "*|*" --sub-scene-area "*|*" --filter-point-cloud "*) ;;
    *"/scene_"[0-9]*) exec "$0.real" "$@" --crop-to-roi 0;;
    *"/scene.mvs"*) echo "DensifyPointCloud wrapper: exit 137 in place of the single pass"; exit 137;;
  esac
  exec "$0.real" "$@"
  WRAP
  chmod +x "$bin/DensifyPointCloud"
|||;

// Tiled fusion of the 1272-image flown render peaked at 38.9 GiB sampled (mapping-sim-tiled-qqxdn).
// lancer allocates 123 GiB since its memory split changed (2026-12-23); 100Gi leaves the rest for
// the notebook pod and the node's own work.
local odmResources = { requests: { cpu: '8', memory: '16Gi' }, limits: { memory: '100Gi' } };

// The ODM settings the house runs settled on (coordinator mapping/house-model-experiments.md; the
// baseline geography's build, mapping-sim/baselines/bond-2026-02-21-house-2-min40-core/README.md on
// the datasets share), for every run, flown or rendered. They go before odm-args, so a run's own
// flags override them.
// Feature count against feature image size, on synthetic stills: coordinator mapping/sim/experiments.md, topic 9.
local odmSettledArgs = '--feature-quality ultra --min-num-features 30000 --pc-quality high --use-3dmesh ' +
                       '--mesh-size 2000000 --mesh-octree-depth 12 --orthophoto-resolution 1 --dem-resolution 1 ' +
                       '--dsm --dtm --pc-classify --crop 0';

// ODM's project is runs/<run>/, with the render's images/ mounted into it read-only so that no
// run can change a render, and the render's geo.txt as the priors. run.json records what ran.
local odmTemplate = onLancer + inputs(['run', 'render', 'odm-args', 'odm-image']) {
  name: 'odm',
  // Through bash rather than the image's entrypoint so odm-args can carry several flags.
  script: {
    image: '{{inputs.parameters.odm-image}}',
    command: ['bash'],
    source: |||
      set -euo pipefail
      render='/data/renders/{{inputs.parameters.render}}'
      run='/data/runs/{{inputs.parameters.run}}'
    ||| + densifyWrapper + |||
      python3 - "$render" "$run" <<'EOF'
      import datetime, hashlib, json, pathlib, sys
      render, run = map(pathlib.Path, sys.argv[1:])
      (run / "run.json").write_text(json.dumps({
          "render": "{{inputs.parameters.render}}",
          "render_manifest_sha256": hashlib.sha256((render / "manifest.json").read_bytes()).hexdigest(),
          "odm_image": "{{inputs.parameters.odm-image}}",
          "odm_args": "{{inputs.parameters.odm-args}}",
          "odm_settled_args": "%s",
          "opensfm_rig": (run / "opensfm" / "rig_assignments.json").exists(),
          "started_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
      }, indent=1))
      EOF
      odm() {
        python3 /code/run.py --project-path /data/runs '{{inputs.parameters.run}}' \
          --geo "$render/geo.txt" \
          --camera-lens fisheye_opencv --end-with opensfm --max-concurrency 16 \
          %s {{inputs.parameters.odm-args}}
      }
      # With a rig, ODM's export_geocoords cannot set a rig shot's pose ("Cannot set an immutable
      # pose"). ODM stops after reconstruct when split_merge_stop_at_reconstruction.txt is in
      # opensfm/; each shot in reconstruction.json carries its solved world pose, so without the
      # rig sections it loads as plain shots with the same poses. The rig solution is kept as
      # reconstruction.rig.json, and the second ODM run carries on from the stripped file.
      if [ -f "$run/opensfm/rig_assignments.json" ]; then
        touch "$run/opensfm/split_merge_stop_at_reconstruction.txt"
        odm
        python3 - "$run/opensfm" <<'EOF'
      import json, pathlib, sys
      opensfm = pathlib.Path(sys.argv[1])
      path = opensfm / "reconstruction.json"
      reconstructions = json.loads(path.read_text())
      if any("rig_instances" in r for r in reconstructions):
          (opensfm / "reconstruction.rig.json").write_text(path.read_text())
          for r in reconstructions:
              r.pop("rig_cameras", None)
              r.pop("rig_instances", None)
          path.write_text(json.dumps(reconstructions))
      EOF
        rm "$run/opensfm/split_merge_stop_at_reconstruction.txt"
      fi
      odm
    ||| % [odmSettledArgs, odmSettledArgs],
    resources: odmResources,
    volumeMounts: [
      dataMount,
      {
        name: 'data',
        subPath: 'renders/{{inputs.parameters.render}}/images',
        mountPath: '/data/runs/{{inputs.parameters.run}}/images',
        readOnly: true,
      },
    ],
  },
};

// imagesets/ at /imagesets, beside mapping-sim/ at /data as the two sit on the datasets share, so
// the links in runs/<run>/images/ (../../../../imagesets/...) resolve both here and wherever the
// datasets share is mounted whole.
local imagesetsMount = { name: 'imagesets', mountPath: '/imagesets', readOnly: true };

// ODM on flown images: runs/<run>/images/ holds a link to each file the images globs match, named
// <imageset directory>-<file> since files in different imagesets can share a name. Positions come
// from the images' EXIF; there are no priors and no truth, so no score. run.json records each
// image's source and SHA-256.
local odmImagesetTemplate = onLancer + inputs(['run', 'images', 'odm-args', 'odm-image']) {
  name: 'odm',
  script: {
    image: '{{inputs.parameters.odm-image}}',
    command: ['bash'],
    source: |||
      set -euo pipefail
      run='/data/runs/{{inputs.parameters.run}}'
      mkdir -p "$run/images"
      set -f
      patterns=({{inputs.parameters.images}})
      set +f
      shopt -s nullglob
      for pattern in "${patterns[@]}"; do
        files=(/imagesets/$pattern)
        if [ ${#files[@]} -eq 0 ]; then echo "no images match $pattern"; exit 1; fi
        for f in "${files[@]}"; do
          ln -sfn "../../../..$f" "$run/images/$(basename "$(dirname "$f")")-$(basename "$f")"
        done
      done
    ||| + densifyWrapper + |||
      python3 - "$run" <<'EOF'
      import datetime, hashlib, json, os, pathlib, sys
      run = pathlib.Path(sys.argv[1])
      images = {}
      for link in sorted((run / "images").iterdir()):
          digest = hashlib.sha256()
          with open(link, "rb") as f:
              for block in iter(lambda: f.read(1 << 20), b""):
                  digest.update(block)
          images[link.name] = {"source": os.readlink(link), "sha256": digest.hexdigest()}
      (run / "run.json").write_text(json.dumps({
          "images_globs": "{{inputs.parameters.images}}",
          "images": images,
          "odm_image": "{{inputs.parameters.odm-image}}",
          "odm_args": "{{inputs.parameters.odm-args}}",
          "odm_settled_args": "%s",
          "started_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
      }, indent=1))
      EOF
      exec python3 /code/run.py --project-path /data/runs '{{inputs.parameters.run}}' \
        --end-with opensfm --max-concurrency 16 \
        %s {{inputs.parameters.odm-args}}
    ||| % [odmSettledArgs, odmSettledArgs],
    resources: odmResources,
    volumeMounts: [dataMount, imagesetsMount],
  },
};

local flightsMount = { name: 'flights', mountPath: '/flights', readOnly: true };

// A flight's campod stills: priors first, into a new runs/<run>/ (which must not exist), from
// coordinator's flight_priors.py -- the FC's own pose at the PPS edges around each exposure, through
// the flight's derived/time-sync-fc-map.csv; with `stills` (a list file under /data, one name per
// line, e.g. from coordinator's select-stills.ipynb) only those. run.json starts here with the flight,
// the pods, the list and the commit that wrote the priors.
local flightPriorsTemplate = inputs(['run', 'flight', 'pods', 'stills', 'priors-args', 'rig', 'rig-config', 'opensfm-config', 'revision']) {
  name: 'priors',
  script: {
    image: notebookImage,
    imagePullPolicy: 'Always',
    command: ['bash'],
    source: cloneScript + |||
      run='/data/runs/{{inputs.parameters.run}}'
      mkdir -p /data/runs
      mkdir "$run"
      cd /tmp/coordinator
      stills='{{inputs.parameters.stills}}'
      python3 -m mapping.flight_priors '/flights/{{inputs.parameters.flight}}' "$run" \
        --pods '{{inputs.parameters.pods}}' ${stills:+--stills "/data/$stills"} {{inputs.parameters.priors-args}}
      # The ODM step writes stills-meta.json's XMP (each still's speed) into its copies with this.
      cp mapping/write_still_xmp.py "$run/"
      # OpenSfM settings ODM has no option for (e.g. rig_translation_sd), one "key: value" per
      # ';'-separated entry; ODM appends the file to OpenSfM's config (coordinator
      # mapping/odm/patches/odm/0004-opensfm-config-from-project.patch).
      opensfm_config='{{inputs.parameters.opensfm-config}}'
      if [ -n "$opensfm_config" ]; then
        printf '%s\n' "$opensfm_config" | tr ';' '\n' | sed 's/^ *//' > "$run/opensfm-config.yaml"
        cat "$run/opensfm-config.yaml"
      fi
      # OpenSfM's rig model (coordinator mapping/flight_rig.py): one pose per capture, the mounts
      # held to the rig config under OpenSfM's loose rig priors -- flight runs' default (Seth).
      if [ '{{inputs.parameters.rig}}' = yes ]; then
        python3 -m mapping.flight_rig '/flights/{{inputs.parameters.flight}}' "$run" --rig '{{inputs.parameters.rig-config}}'
      fi
      python3 - "$run" "$sha" "$stills" <<'EOF'
      import hashlib, json, pathlib, sys
      run, sha, stills = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
      (run / "run.json").write_text(json.dumps({
          "flight": "{{inputs.parameters.flight}}",
          "pods": "{{inputs.parameters.pods}}",
          "stills": stills and {"file": stills, "sha256": hashlib.sha256((pathlib.Path("/data") / stills).read_bytes()).hexdigest()},
          "priors_args": "{{inputs.parameters.priors-args}}",
          "rig": "{{inputs.parameters.rig}}" == "yes" and "{{inputs.parameters.rig-config}}",
          "opensfm_config": "{{inputs.parameters.opensfm-config}}",
          "priors_coordinator_commit": sha,
      }, indent=1))
      EOF
    |||,
    resources: { requests: { cpu: '500m', memory: '2Gi' }, limits: { memory: '4Gi' } },
    volumeMounts: [dataMount, flightsMount],
  },
};

// ODM on the stills geo.txt names. They are copied from the flight's captures/ into a pod-local
// emptyDir mounted as runs/<run>/images, so the share gets neither a second copy nor links; when the
// pod ends, that directory is empty on the share and run.json says where each image came from, with
// its SHA-256. With `masks` (a directory under /data), a still of a pod with campod-<pod>.png there
// gets that file as <stem>_mask.png beside it, which ODM takes as the still's mask (black is ignored).
local odmFlightTemplate = onLancer + inputs(['run', 'flight', 'masks', 'odm-args', 'odm-image']) {
  name: 'odm',
  script: {
    image: '{{inputs.parameters.odm-image}}',
    command: ['bash'],
    source: |||
      set -euo pipefail
      run='/data/runs/{{inputs.parameters.run}}'
      captures='/flights/{{inputs.parameters.flight}}/captures'
      masks='{{inputs.parameters.masks}}'
      n=0
      while read -r name _; do
        pod="${name%%_*}"
        src=$(ls "$captures/$pod"/*/"$name")
        cp "$src" "$run/images/"
        if [ -n "$masks" ] && [ -f "/data/$masks/$pod.png" ]; then
          cp "/data/$masks/$pod.png" "$run/images/${name%.*}_mask.png"
        fi
        n=$((n + 1))
      done < <(tail -n +2 "$run/geo.txt")
      echo "$n stills, $(ls "$run/images" | grep -c '_mask\.png$' || true) masks"

    ||| + densifyWrapper + |||
      python3 - "$run" "$captures" <<'EOF'
      import datetime, hashlib, json, pathlib, sys
      run, captures = map(pathlib.Path, sys.argv[1:])
      images, masks = {}, {}
      for f in sorted((run / "images").iterdir()):
          if f.stem.endswith("_mask"):
              masks[f.name] = hashlib.sha256(f.read_bytes()).hexdigest()
              continue
          source = next(captures.glob(f"{f.name.split('_')[0]}/*/{f.name}"))
          images[f.name] = {"source": str(source), "sha256": hashlib.sha256(f.read_bytes()).hexdigest()}
      record = json.loads((run / "run.json").read_text())
      record.update({
          "images": images,
          "masks": {"dir": "{{inputs.parameters.masks}}", "files": masks},
          "geo_sha256": hashlib.sha256((run / "geo.txt").read_bytes()).hexdigest(),
          "odm_image": "{{inputs.parameters.odm-image}}",
          "odm_args": "{{inputs.parameters.odm-args}}",
          "odm_settled_args": "%s",
          "opensfm_rig": (run / "opensfm" / "rig_assignments.json").exists(),
          "started_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
      })
      (run / "run.json").write_text(json.dumps(record, indent=1))
      EOF
      # Each still's speed as the XMP tags ODM reads (coordinator mapping/write_still_xmp.py), for
      # --rolling-shutter. After the record, so its SHA-256s are the captured files'.
      python3 "$run/write_still_xmp.py" "$run/stills-meta.json" "$run/images"
      odm() {
        python3 /code/run.py --project-path /data/runs '{{inputs.parameters.run}}' \
          --geo "$run/geo.txt" --camera-lens fisheye_opencv --end-with opensfm --max-concurrency 16 \
          %s {{inputs.parameters.odm-args}}
      }
      # With a rig, as in the sim's ODM step: stop after reconstruct, keep the rig solution as
      # reconstruction.rig.json, strip its rig sections so export_geocoords takes the shots, go on.
      if [ -f "$run/opensfm/rig_assignments.json" ]; then
        touch "$run/opensfm/split_merge_stop_at_reconstruction.txt"
        odm
        python3 - "$run/opensfm" <<'EOF'
      import json, pathlib, sys
      opensfm = pathlib.Path(sys.argv[1])
      path = opensfm / "reconstruction.json"
      reconstructions = json.loads(path.read_text())
      if any("rig_instances" in r for r in reconstructions):
          (opensfm / "reconstruction.rig.json").write_text(path.read_text())
          for r in reconstructions:
              r.pop("rig_cameras", None)
              r.pop("rig_instances", None)
          path.write_text(json.dumps(reconstructions))
      EOF
        rm "$run/opensfm/split_merge_stop_at_reconstruction.txt"
      fi
      odm
    ||| % [odmSettledArgs, odmSettledArgs],
    resources: odmResources,
    volumeMounts: [
      dataMount,
      flightsMount,
      { name: 'stills', mountPath: '/data/runs/{{inputs.parameters.run}}/images' },
    ],
  },
};

// OpenSfM's rig files in runs/<run>/opensfm/ before ODM runs, so it reconstructs the cameras as one
// rig: a pose per capture, the mounts shared (coordinator's opensfm_rig.py).
local rigTemplate = inputs(['run', 'render', 'revision']) {
  name: 'rig',
  script: {
    image: notebookImage,
    imagePullPolicy: 'Always',
    command: ['bash'],
    source: cloneScript + |||
      cd /tmp/coordinator
      python3 -m mapping.sim.opensfm_rig '/data/renders/{{inputs.parameters.render}}' \
        '/data/runs/{{inputs.parameters.run}}/opensfm'
    |||,
    resources: { requests: { cpu: '100m', memory: '256Mi' }, limits: { memory: '1Gi' } },
    volumeMounts: [dataMount],
  },
};

local scoreTemplate = inputs(['run', 'render', 'revision']) {
  name: 'score',
  script: {
    image: notebookImage,
    imagePullPolicy: 'Always',
    command: ['bash'],
    source: cloneScript + |||
      run='/data/runs/{{inputs.parameters.run}}'
      # OpenSfM's frame, the truth's; ODM puts its UTM copy at reconstruction.json.
      cd /tmp/coordinator
      python3 -m mapping.sim.score '/data/renders/{{inputs.parameters.render}}' \
        "$run/opensfm/reconstruction.topocentric.json" --json "$run/score.json"
      python3 - "$run/run.json" "$sha" <<'EOF'
      import json, pathlib, sys
      path = pathlib.Path(sys.argv[1])
      record = json.loads(path.read_text())
      record["score_coordinator_commit"] = sys.argv[2]
      path.write_text(json.dumps(record, indent=1))
      EOF
    |||,
    resources: { requests: { cpu: '500m', memory: '1Gi' }, limits: { memory: '4Gi' } },
    volumeMounts: [dataMount],
  },
};

// The exit handler: whether the steps succeeded or not, record the run into <dir>/run-record/<workflow>/,
// where <dir> is the run, else the render, the workflow wrote (neither: no record). coordinator's
// mapping/run_record.py captures the Workflow object, Mimir's series and Loki's logs as received,
// after two minutes for the last scrape; mapping/run-record.ipynb renders them beside the capture.
local runRecordTemplate = inputs(['render', 'run', 'revision']) {
  name: 'run-record',
  script: {
    image: notebookImage,
    imagePullPolicy: 'Always',
    command: ['bash'],
    source: |||
      out='{{inputs.parameters.run}}'
      [ -n "$out" ] || out='{{inputs.parameters.render}}'
      if [ -z "$out" ]; then echo "the workflow wrote no run or render: no record"; exit 0; fi
    ||| + cloneScript + |||
      record="$out/run-record/{{workflow.name}}"
      cd /tmp/coordinator
      python3 -m mapping.run_record '{{workflow.name}}' "$record" --settle-s 120
      papermill -k python3 mapping/run-record.ipynb "$record/run-record.ipynb" -p record_dir "$record"
    |||,
    resources: { requests: { cpu: '500m', memory: '2Gi' }, limits: { memory: '4Gi' } },
    volumeMounts: [dataMount],
  },
};

// ODM built from source with its own Dockerfile (coordinator#971, coordinator#972), with coordinator's
// patches (mapping/odm/patches/), pushed to ghcr and kept nowhere else: what went into it is in the
// image's labels.
local buildahImage = 'quay.io/buildah/stable:v1.46.1-immutable@sha256:12132e724a8a5c7e6970c3fced03f3db6c8077d9afa08803df274df4cf3de846';
local odmRepo = 'https://github.com/OpenDroneMap/ODM.git';
local odmBuildImage = 'ghcr.io/symmatree/tiles/odm';

// A classic GitHub token with write:packages, which ghcr needs from outside Actions; its
// `password` field becomes the Secret's key of that name.
local registryTokenItem = op.item.new(
  'github-tiles-package-builder',
  'vaults/' + APP.vault_name + '/items/github-tiles-package-builder'
);
local registryTokenEnv = {
  name: 'GHCR_TOKEN',
  valueFrom: { secretKeyRef: { name: registryTokenItem.metadata.name, key: 'password' } },
};
// The token's owner, from GitHub's API, is the registry user.
local registryUser = |||
  login=$(curl -fsS -H "Authorization: Bearer $GHCR_TOKEN" https://api.github.com/user |
    sed -n 's/.*"login": *"\([^"]*\)".*/\1/p' | head -1)
|||;
local registryLogin = registryUser + |||
  echo "$GHCR_TOKEN" | buildah login -u "$login" --password-stdin ghcr.io
|||;

// Before anything long: the token is valid, carries write:packages, and ghcr accepts it for a push
// to the image. ghcr's token exchange answers 403 to credentials it refuses and 200 to none, so the
// credentials go with it. Not `buildah login`: unprivileged, buildah cannot make its user namespace.
local registryCheckTemplate = {
  name: 'check-registry',
  script: {
    image: buildahImage,
    command: ['bash'],
    env: [registryTokenEnv],
    source: |||
      set -euo pipefail
      scopes=$(curl -fsS -o /dev/null -D - -H "Authorization: Bearer $GHCR_TOKEN" https://api.github.com/user |
        sed -n 's/^[Xx]-[Oo][Aa]uth-[Ss]copes: *//p' | tr -d ' \r')
      echo "token scopes: $scopes"
      case ",$scopes," in
        *,write:packages,*) ;;
        *) echo "the token has no write:packages scope"; exit 1;;
      esac
    ||| + registryUser + |||
      curl -fsS -o /dev/null -u "$login:$GHCR_TOKEN" \
        'https://ghcr.io/token?service=ghcr.io&scope=repository:%s:push,pull'
      echo "ghcr accepts $login's token for a push to %s"
    ||| % [std.strReplace(odmBuildImage, 'ghcr.io/', ''), odmBuildImage],
    resources: { requests: { cpu: '100m', memory: '128Mi' }, limits: { memory: '512Mi' } },
  },
};

// The source, in an init container on the build's pod: ODM at odm-ref, coordinator at revision, the
// ODM patches applied in name order, and the OpenSfM ones copied to where coordinator's ODM patch
// hooks them into OpenSfM's PATCH_COMMAND. build.env carries what went in to the build's labels.
local odmSourceScript = |||
  set -euo pipefail
  git clone --quiet --depth 1 --branch '{{inputs.parameters.odm-ref}}' %s /src/odm
  git clone --quiet --depth 1 --branch '{{inputs.parameters.revision}}' %s /src/coordinator
  patches=/src/coordinator/mapping/odm/patches
  for p in $(cd "$patches/odm" && ls *.patch | sort); do
    git -C /src/odm apply "$patches/odm/$p"
    echo "applied $p"
  done
  # OpenSfM patches, if there are any (git keeps no empty opensfm/).
  shopt -s nullglob
  opensfm=("$patches"/opensfm/*.patch)
  mkdir /src/odm/SuperBuild/cmake/opensfm-patches
  for p in "${opensfm[@]}"; do cp "$p" /src/odm/SuperBuild/cmake/opensfm-patches/; done
  {
    echo "ODM_COMMIT=$(git -C /src/odm rev-parse HEAD)"
    echo "COORDINATOR_COMMIT=$(git -C /src/coordinator rev-parse HEAD)"
    echo "ODM_PATCHES='$(cd "$patches/odm" && ls *.patch | sort | tr '\n' ' ')'"
    echo "OPENSFM_PATCHES='$(for p in "${opensfm[@]}"; do basename "$p"; done | tr '\n' ' ')'"
  } > /src/build.env
  cat /src/build.env
||| % [odmRepo, coordinatorRepo];

// buildah, as tiles' own image builds use, privileged so it can run the Dockerfile's RUN steps; its
// storage is local disk on lancer. ODM's SuperBuild compiles with every core it sees. Tags follow
// tiles' image builds (docker/metadata-action): the coordinator branch, and sha-<commit>.
local odmBuildTemplate = onLancer + inputs(['odm-ref', 'revision']) {
  name: 'build',
  initContainers: [{
    name: 'source',
    image: notebookImage,
    imagePullPolicy: 'Always',
    command: ['bash', '-c', odmSourceScript],
    volumeMounts: [{ name: 'src', mountPath: '/src' }],
  }],
  script: {
    image: buildahImage,
    command: ['bash'],
    source: |||
      set -euo pipefail
      . /src/build.env
      branch_tag=$(echo '{{inputs.parameters.revision}}' | tr '/' '-')
      sha_tag="sha-${COORDINATOR_COMMIT:0:7}"
      buildah --storage-driver overlay build --layers -f Dockerfile \
        --label "org.symmatree.odm.ref={{inputs.parameters.odm-ref}}" \
        --label "org.symmatree.odm.commit=$ODM_COMMIT" \
        --label "org.symmatree.coordinator.revision={{inputs.parameters.revision}}" \
        --label "org.symmatree.coordinator.commit=$COORDINATOR_COMMIT" \
        --label "org.symmatree.odm.patches=$ODM_PATCHES" \
        --label "org.symmatree.opensfm.patches=$OPENSFM_PATCHES" \
        -t localhost/odm:build /src/odm
    ||| + registryLogin + |||
      for tag in "$branch_tag" "$sha_tag"; do
        buildah --storage-driver overlay push --digestfile /tmp/digest localhost/odm:build "docker://%s:$tag"
        echo "pushed %s:$tag@$(cat /tmp/digest)"
      done
    ||| % [odmBuildImage, odmBuildImage],
    env: [registryTokenEnv],
    securityContext: { privileged: true },
    resources: { requests: { cpu: '16', memory: '24Gi' }, limits: { memory: '48Gi' } },
    volumeMounts: [{ name: 'src', mountPath: '/src' }, { name: 'containers', mountPath: '/var/lib/containers' }],
  },
};

local step(stepName, template, params) = {
  name: stepName,
  template: template.name,
  arguments: { parameters: [{ name: k, value: params[k] } for k in std.objectFields(params)] },
};
local p(n) = '{{workflow.parameters.%s}}' % n;

local dataVolume = { name: 'data', persistentVolumeClaim: { claimName: runsPvc.metadata.name } };
local imagesetsVolume = { name: 'imagesets', persistentVolumeClaim: { claimName: imagesetsPvc.metadata.name, readOnly: true } };
local flightsVolume = { name: 'flights', persistentVolumeClaim: { claimName: flightsPvc.metadata.name, readOnly: true } };
// About 2 GB of stills for 1000 campod frames.
local stillsVolume = { name: 'stills', emptyDir: { sizeLimit: '20Gi' } };

// written: the render and run directories the steps write, '' for neither, for the exit handler's record.
local workflowTemplate(wtName, parameters, steps, templates, written, volumes=[dataVolume]) = {
  apiVersion: 'argoproj.io/v1alpha1',
  kind: 'WorkflowTemplate',
  metadata: { name: wtName },
  spec: {
    serviceAccountName: serviceAccount.metadata.name,
    entrypoint: 'main',
    onExit: 'exit',
    ttlStrategy: { secondsAfterCompletion: 604800 },
    arguments: { parameters: parameters },
    volumes: volumes,
    templates: [
      { name: 'main', steps: [[s] for s in steps] },
      { name: 'exit', steps: [[step('run-record', runRecordTemplate, written { revision: p('revision') })]] },
    ] + templates + [runRecordTemplate],
  },
};

// Parameters shared by the templates below.
local configParam = { name: 'config', value: 'mapping/sim/configs/as-built.yaml' };  // path in coordinator
local revisionParam = { name: 'revision', value: 'main' };  // coordinator branch or tag
local renderArgsParam = { name: 'render-args', value: '' };  // e.g. "--scale 0.25 --limit 10"
local odmArgsParam = { name: 'odm-args', value: '' };  // after the fixed ODM flags
local odmImageParam = { name: 'odm-image', value: odmImage };  // e.g. an odm-build image
local rigParam = { name: 'rig', value: 'no' };  // 'yes': reconstruct the cameras as one rig
// Flight runs reconstruct as a rig by default, under OpenSfM's loose rig priors (Seth, 2026-12-14);
// 'no' is the free solve, the occasional check.
local flightRigParam = { name: 'rig', value: 'yes' };
local rigConfigParam = { name: 'rig-config', value: 'mapping/rigs/rekon10.yaml' };  // path in coordinator
local opensfmConfigParam = { name: 'opensfm-config', value: '' };  // e.g. 'rig_translation_sd: 0.005; rig_rotation_sd: 0.01'
local rigStep(run, render) =
  step('rig', rigTemplate, { run: run, render: render, revision: p('revision') })
  + { when: "'%s' == 'yes'" % p('rig') };

// Render only: renders/<render>/.
local renderWorkflow = workflowTemplate(
  'sim-render',
  [{ name: 'render' }, configParam, revisionParam, renderArgsParam],
  [step('render', renderTemplate, { render: p('render'), config: p('config'), revision: p('revision'), 'render-args': p('render-args') })],
  [renderTemplate],
  { render: '/data/renders/' + p('render'), run: '' },
);

// Process an existing render into runs/<run>/ and score it.
local processWorkflow = workflowTemplate(
  'sim-process',
  [{ name: 'run' }, { name: 'render' }, revisionParam, odmArgsParam, odmImageParam, rigParam],
  [
    rigStep(p('run'), p('render')),
    step('odm', odmTemplate, { run: p('run'), render: p('render'), 'odm-args': p('odm-args'), 'odm-image': p('odm-image') }),
    step('score', scoreTemplate, { run: p('run'), render: p('render'), revision: p('revision') }),
  ],
  [rigTemplate, odmTemplate, scoreTemplate],
  { render: '', run: '/data/runs/' + p('run') },
);

// Both, with the render and the run sharing one name.
local allWorkflow = workflowTemplate(
  'sim-render-process',
  [{ name: 'name' }, configParam, revisionParam, renderArgsParam, odmArgsParam, odmImageParam, rigParam],
  [
    step('render', renderTemplate, { render: p('name'), config: p('config'), revision: p('revision'), 'render-args': p('render-args') }),
    rigStep(p('name'), p('name')),
    step('odm', odmTemplate, { run: p('name'), render: p('name'), 'odm-args': p('odm-args'), 'odm-image': p('odm-image') }),
    step('score', scoreTemplate, { run: p('name'), render: p('name'), revision: p('revision') }),
  ],
  [renderTemplate, rigTemplate, odmTemplate, scoreTemplate],
  { render: '/data/renders/' + p('name'), run: '/data/runs/' + p('name') },
);

// Flown images from imagesets/ into runs/<run>/. images: globs under imagesets/, space-separated.
local imagesetWorkflow = workflowTemplate(
  'imageset',
  [{ name: 'run' }, { name: 'images' }, revisionParam, odmArgsParam, odmImageParam],
  [step('odm', odmImagesetTemplate, { run: p('run'), images: p('images'), 'odm-args': p('odm-args'), 'odm-image': p('odm-image') })],
  [odmImagesetTemplate],
  { render: '', run: '/data/runs/' + p('run') },
  [dataVolume, imagesetsVolume],
);

// A flight's campod stills into runs/<run>/: flight is a path under flights/
// (rekon10/2026-12-06-four-no-cap); pods is comma-separated corners (ne,nw,se); priors-args goes to
// flight_priors.py (e.g. --map-from se=ne for a pod the time-sync map has no edges for); stills is a
// list file under the share's mapping-sim/ (inputs/stills/...), empty for every still of the pods;
// masks a directory under it (inputs/masks/<flight>), empty for none.
local flightWorkflow = workflowTemplate(
  'flight',
  [{ name: 'run' }, { name: 'flight' }, { name: 'pods' }, { name: 'stills', value: '' }, { name: 'masks', value: '' }, { name: 'priors-args', value: '' }, flightRigParam, rigConfigParam, opensfmConfigParam, revisionParam, odmArgsParam, odmImageParam],
  [
    step('priors', flightPriorsTemplate, { run: p('run'), flight: p('flight'), pods: p('pods'), stills: p('stills'), 'priors-args': p('priors-args'), rig: p('rig'), 'rig-config': p('rig-config'), 'opensfm-config': p('opensfm-config'), revision: p('revision') }),
    step('odm', odmFlightTemplate, { run: p('run'), flight: p('flight'), masks: p('masks'), 'odm-args': p('odm-args'), 'odm-image': p('odm-image') }),
  ],
  [flightPriorsTemplate, odmFlightTemplate],
  { render: '', run: '/data/runs/' + p('run') },
  [dataVolume, flightsVolume, stillsVolume],
);

// ODM from source to ghcr: odm-ref is an ODM tag or branch (v3.6.2), revision the coordinator branch
// whose patches go in.
local containersVolume = { name: 'containers', emptyDir: { sizeLimit: '300Gi' } };
local srcVolume = { name: 'src', emptyDir: { sizeLimit: '5Gi' } };
local odmBuildWorkflow = workflowTemplate(
  'odm-build',
  [{ name: 'odm-ref', value: 'v3.6.2' }, revisionParam],
  [
    step('check-registry', registryCheckTemplate, {}),
    step('build', odmBuildTemplate, { 'odm-ref': p('odm-ref'), revision: p('revision') }),
  ],
  [registryCheckTemplate, odmBuildTemplate],
  { render: '', run: '' },
  [dataVolume, srcVolume, containersVolume],
);

{
  runsPv: runsPv,
  runsPvc: runsPvc,
  imagesetsPv: imagesetsPv,
  imagesetsPvc: imagesetsPvc,
  flightsPv: flightsPv,
  flightsPvc: flightsPvc,
  serviceAccount: serviceAccount,
  workflowRole: workflowRole,
  workflowRoleBinding: workflowRoleBinding,
  renderWorkflow: renderWorkflow,
  processWorkflow: processWorkflow,
  allWorkflow: allWorkflow,
  imagesetWorkflow: imagesetWorkflow,
  flightWorkflow: flightWorkflow,
  registryTokenItem: registryTokenItem,
  odmBuildWorkflow: odmBuildWorkflow,
}
