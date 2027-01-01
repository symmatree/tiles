# mapping

Runs coordinator's [`mapping/`](https://github.com/symmatree/coordinator/tree/main/mapping) on the
cluster: ODM (the CLI, as far as OpenSfM) on a flight's campod stills, on flown imagesets, or on a
synthetic capture rendered with a known answer and then scored against that truth. One body of code
serves all three (coordinator `mapping/`; the sim is `mapping/sim/`). Argo WorkflowTemplates,
submitted per run; nothing is scheduled. Prod (`tiles`) only, because the render and ODM steps are pinned to
lancer.

WebODM and NodeODM (the [`odm`](../odm/) environment) are not involved: this calls the ODM CLI
directly, so the run's flags, outputs and intermediate `opensfm/` directory are all under our
control.

## Layout

The NAS `datasets` share's `mapping-sim/`, mounted at `/data`, the same split as `imagesets/` and
`odm-maps/`:

- `renders/<render>/` -- a rendered capture: `images/`, `geo.txt`, `truth.json`, and
  `manifest.json` and `README.md` recording the coordinator commit, command, config and file
  hashes that produced it. Written once; rendering into an existing name fails.
- `runs/<run>/` -- one processing of one render: ODM's project directory, with the render's
  `images/` mounted into it read-only and the render's `geo.txt` as the priors, plus `run.json`
  (render name, SHA-256 of its manifest, ODM image and arguments, start time, the coordinator
  commit that scored it) and `score.json`.
- `inputs/` -- files that runs' `odm-args` name, such as a `--boundary` GeoJSON.

Any number of runs can read one render. ODM 3.6.2 writes into `images/` only for video frame
extraction and sky or background masks (`--sky-removal`, `--bg-removal`), which the read-only
mount does not allow.

A run of flown images (`imageset`) has no render: the share's `imagesets/` is mounted
read-only at `/imagesets`, and `runs/<run>/images/` holds a relative link to each image it uses,
named `<imageset directory>-<file>` (`2026-02-21-grid-DJI_0820.JPG`), which resolves wherever the
datasets share is mounted whole. Its `run.json` has each image's source and SHA-256 in place of a
render.

A run of a flight's campod stills (`flight`) has no render either: the share's
`flights/` is mounted read-only at `/flights`. The priors step writes `geo.txt` and `priors.json`
into a new `runs/<run>/` with coordinator's `mapping/flight_priors.py` (each still at
the FC's own `CAM` pose around its exposure, through the flight's `derived/time-sync-fc-map.csv`).
The ODM step copies the stills `geo.txt` names (with a mask beside each still whose pod has one)
from `captures/` into a pod-local `emptyDir` mounted as `runs/<run>/images/`, so the share gets neither a second copy nor links; after the run that
directory is empty, and `run.json` has each image's source path and SHA-256.

## WorkflowTemplates

| template | parameters | does |
|---|---|---|
| `sim-render` | `render`, `config`, `revision`, `render-args` | render into `renders/<render>/` |
| `sim-process` | `run`, `render`, `revision`, `odm-args` | ODM to the end of OpenSfM in `runs/<run>/`, then score |
| `sim-render-process` | `name`, `config`, `revision`, `render-args`, `odm-args` | both, render and run both called `<name>` |
| `imageset` | `run`, `images`, `odm-args` | ODM to the end of OpenSfM in `runs/<run>/` on flown images, positions from their EXIF; no score |
| `flight` | `run`, `flight`, `pods`, `stills`, `masks`, `priors-args`, `rig`, `rig-config`, `revision`, `odm-args` | priors from coordinator `flight_priors.py`, then ODM to the end of OpenSfM in `runs/<run>/` on a flight's campod stills (all of the pods', or a list), masked where `masks` has a pod's mask; no score |

| parameter | default | |
|---|---|---|
| `config` | `mapping/sim/configs/as-built.yaml` | path in the coordinator repo |
| `revision` | `main` | coordinator branch or tag, for render, score and flight priors |
| `render-args` | empty | after `--jobs 16`, e.g. `--scale 0.25 --limit 10` |
| `odm-args` | empty | after `--geo ... --camera-lens fisheye_opencv --end-with opensfm --max-concurrency 16`; for `imageset`, after `--end-with opensfm --max-concurrency 16`. These also come after the settled settings below, so a flag here overrides one there |
| `images` | | globs under `imagesets/`, space-separated, e.g. `bond_ave/2026-02-21-grid/*.JPG`; one that matches nothing fails the step |
| `flight` | | a flight directory under `flights/`, e.g. `rekon10/2026-12-06-four-no-cap` |
| `pods` | | comma-separated corners whose stills to use, e.g. `ne,nw,se`; a pod with no stills fails the step |
| `stills` | empty | a list file under the share's `mapping-sim/`, one still name per line, e.g. `inputs/stills/2026-12-06-four-no-cap-rotation-under-10.txt` from coordinator `mapping/select-stills.ipynb`; only those stills. Empty: every still of the pods |
| `masks` | empty | a directory under the share's `mapping-sim/` holding `campod-<pod>.png` (black is the vehicle), e.g. `inputs/masks/2026-12-06-four-no-cap` from coordinator `mapping/vehicle_mask.py`; each still of that pod gets it as `<stem>_mask.png`, ODM's mask convention. Empty: no masks |
| `priors-args` | empty | after `flight_priors.py <flight> <run> --pods <pods>`, e.g. `--map-from se=ne` for a pod the time-sync map has no edges for |
| `rig` | `no` for `sim-process` and `sim-render-process`; `yes` for `flight` | `yes`: OpenSfM's rig model, one pose per capture with the mounts shared (coordinator `mapping/sim/opensfm_rig.py` for a render, `mapping/flight_rig.py` for a flight), the mounts held under OpenSfM's rig priors (`rig_translation_sd`, `rig_rotation_sd`, 0.1 m and 0.1 rad). Flight runs default to it (Seth, 2026-12-14): it cuts the degrees of freedom and the overfit and puts the error in fewer, more visible places; `no`, the free solve, is the occasional check |
| `rig-config` | `mapping/rigs/rekon10.yaml` | `flight` only: the rig config in coordinator whose mounts the rig starts from |
| `opensfm-config` | empty | `flight` only: OpenSfM settings ODM has no option for, `key: value` entries separated by `;` (for example `rig_translation_sd: 0.005; rig_rotation_sd: 0.01`). Written to `runs/<run>/opensfm-config.yaml` and recorded in `run.json`; an image with coordinator's ODM patch `0004-opensfm-config-from-project` appends it to OpenSfM's `config.yaml`, so it overrides ODM's settings |

**Settled ODM settings.** Every ODM step gives ODM the settings the house runs settled on
(coordinator `mapping/house-model-experiments.md`; the baseline geography's build,
`mapping-sim/baselines/bond-2026-02-21-house-2-min40-core/README.md` on the datasets share), ahead
of `odm-args`: `--feature-quality ultra --min-num-features 30000 --pc-quality high --use-3dmesh
--mesh-size 2000000 --mesh-octree-depth 12 --orthophoto-resolution 1 --dem-resolution 1 --dsm --dtm
--pc-classify --crop 0`. `run.json` records them as `odm_settled_args`. A run's boundary
(`--boundary /data/inputs/<name>.geojson`) and how far it goes (`--end-with`) are its own, in
`odm-args`. Sim runs take them too, so a sim result speaks to the settings flown images use.

Steps:

1. **render** (notebook image, lancer) -- clones coordinator at `revision` and runs
   `python3 -m mapping.sim.render <config> /data/renders/<render> --jobs 16 <render-args>`.
2. **odm** (`opendronemap/odm:3.6.2`, lancer) -- writes `run.json`, then `run.py --project-path
   /data/runs <run> --geo /data/renders/<render>/geo.txt ...`. OpenMVS densifies by tiles:
   `DensifyPointCloud` is wrapped so that ODM's single-pass call exits 137 at once, which sends ODM
   to its tiled path (depth maps with `--fusion-mode 1`, then sub-scenes fused one at a time), and
   each sub-scene's fusion gets `--crop-to-roi 0`.
3. **score** (notebook image) -- clones coordinator at `revision`, `python3 -m mapping.sim.score
   /data/renders/<render> /data/runs/<run>/opensfm/reconstruction.json --json
   /data/runs/<run>/score.json`, and adds its commit to `run.json`.

On exit, succeeded or not, **run-record** (notebook image) clones coordinator at `revision` and
records the run into `runs/<run>/run-record/<workflow>/`, or `renders/<render>/run-record/<workflow>/`
for a render alone (`odm-build` writes neither, so it has no record). Coordinator's
`mapping/run_record.py` waits two minutes for the last cadvisor scrape, then stores as received the
Workflow object, Mimir's series (CPU, memory, disk and network per pod, and every pod on the same
nodes) and Loki's log for each pod; `mapping/run-record.ipynb` renders that capture beside it:
steps, ODM's stages and commands with their durations and usage, curves, neighbours, and
`run-record.json`. The workflow's role can `get` workflows for this. A render's `manifest.json`
lists the files `render.py` wrote, so `run-record/` is not in it.

## Submitting

```bash
argo submit -n mapping --from workflowtemplate/sim-render-process \
  -p name=as-built-$(date +%Y%m%d-%H%M)

argo submit -n mapping --from workflowtemplate/sim-process \
  -p render=as-built-20261105-1200 -p run=as-built-20261105-1200-min-features-20000 \
  -p odm-args='--min-num-features 20000'

argo submit -n mapping --from workflowtemplate/imageset \
  -p run=bond-2026-02-21-house-2-odm362 \
  -p images='bond_ave/2026-02-21-grid/*.JPG bond_ave/2026-02-21-orbit/*.JPG bond_ave/2026-02-21-house-close-orbit/*.JPG' \
  -p odm-args='--boundary /data/inputs/bond-2026-02-21-house-2-boundary.geojson'

argo submit -n mapping --from workflowtemplate/flight \
  -p run=flight-2026-12-06-four-no-cap -p flight=rekon10/2026-12-06-four-no-cap \
  -p pods=ne,nw,se -p priors-args='--map-from se=ne' \
  -p stills=inputs/stills/2026-12-06-four-no-cap-rotation-under-10.txt -p masks=inputs/masks/2026-12-06-four-no-cap
```
