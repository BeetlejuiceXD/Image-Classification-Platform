# Cat and Dog Image Classification Platform

An end-to-end team project that takes a cat-and-dog image classifier from versioned data and training to local camera inference and an AWS-backed review portal. This fork points its DVC cache, model registry, and Edge captures to Heri's own AWS account.

**Team project:** [original repository](https://github.com/Andy-752109/Proyecto04-MLOps)

**Collaborators:**

- [Andy](https://github.com/Andy-752109)
- [Karen Elizabeth González Santana](https://github.com/karenelizabg)
- [Ale Rayas](https://github.com/AleSarahi)
- [Heriberto Vlaminck](https://github.com/BeetlejuiceXD)

## Overview

The project began with an image annotation portal, then added a reproducible DVC pipeline, MLflow experiments, model selection, versioned S3 releases, and an Edge application. The selected PyTorch ResNet-18 model (`1.0.0`) was converted to ONNX and statically quantized to INT8 (`1.0.0-int8`).

The Edge application can capture from a camera or classify an existing image. It verifies the model's SHA-256, runs inference locally, saves the image and a validated JSON event under the same `capture_id`, and uploads both to S3 in the background. Failed uploads remain on disk and can be retried without repeating inference. The portal reads models and captures through `ml-api`; the browser does not access S3 directly.

The fork's three private S3 buckets hold the DVC/MLflow data, model releases, and Edge captures. The import, model hashes, a new Edge upload, and the portal's **Models** and **Edge Captures** views were verified in Heri's account. On December 8, 2026, the portal was rebuilt from this fork on a fresh EC2, its endpoints passed the automated checks, and the EC2 and EBS volume were deleted. No Elastic IP remains reserved for the portal.

### Measured results

| Measure | Original PyTorch | ONNX INT8 |
|---|---:|---:|
| Validation accuracy (131 crops) | 96.18% | 96.18% |
| Inference latency p50 on the test laptop | 23.17 ms | 7.98 ms |
| Model file size | 45.30 MB | 11.43 MB |

The two variants predicted the same class for all 131 validation crops. On the measured laptop, INT8 reduced p50 inference latency by **65.56%** and file size by **74.77%**. The latency measurement excludes camera capture, network transfer, and model startup. See the [quality comparison](docs/p4/comparacion-calidad.md) and [benchmark](docs/p4/benchmark.md) for methods and limitations.

## Video

> **Pending:** add the recorded demo video here.

## Install and run

### Edge inference without a camera

Requirements: Windows x64, Python 3.12, and the verified `model_int8.onnx` file. Inference itself works offline; the ONNX binary is **not committed to Git** and must first be obtained from the private model bucket with authorized access or copied from a verified delivery. The [detailed walkthrough](README-historico.md#inicio-rápido-para-evaluadores-sin-cámara-y-sin-aws) covers PowerShell setup and troubleshooting.

```powershell
git clone https://github.com/BeetlejuiceXD/Image-Classification-Platform.git
cd Image-Classification-Platform
py -3.12 -m venv .venv-edge
.\.venv-edge\Scripts\Activate.ps1
python -m pip install -r edge/requirements.txt
Copy-Item edge/config.example.yaml edge/config.yaml
New-Item -ItemType Directory -Force edge/models | Out-Null
```

Leave `aws.bucket: ""` in `edge/config.yaml` so captures remain local. Place the verified model at `edge/models/model_int8.onnx`. With permission to read this fork's private bucket, replace `YOUR_PROFILE` with your AWS SSO profile to download the exact version in the [Edge registry](models/edge_registry.json):

```powershell
aws sso login --profile YOUR_PROFILE
aws s3api get-object --bucket mlops-p3-models-738154461779 --key models/edge/1.0.0-int8/model_int8.onnx --version-id D9Eb6Tdqm4vZMdBpukZ9HU9bzTnR2Ps8 --profile YOUR_PROFILE edge/models/model_int8.onnx
```

`python -m edge status` must report `sha256: OK` before inference. The repository includes a reference photo for a run without a camera:

```powershell
python -m edge status
python -m edge run --image reports/p4/evidence/prueba-edge-pantalla/images/5ce6c2d4-be72-4e3a-a1b7-ab3d8b583110.jpg
python -m edge export
```

The expected class is `dog`; `export` writes the local events to CSV and JSON. This reproduces a recorded prediction rather than measuring independent model accuracy. The [Edge manual](edge/README.md) covers camera mode, GUI, S3 upload, and retries.

### Local portal

Requirements: Docker Desktop with Compose, local credentials for MariaDB and MinIO, and access to the private AWS buckets for the Models and Edge Captures pages. Copy [`.env.example`](.env.example) to `.env`, fill its local database and object-store values, then start the stack:

```bash
cp .env.example .env
docker compose up --build
```

Open `http://localhost:8080`. The [historical development guide](README-historico.md#despliegue-con-un-solo-comando) documents all services and the separate training/MLflow setup. `docker compose down` stops the local stack while retaining its volumes; `docker compose down -v` also removes its local MariaDB and MinIO data.

### AWS demo portal

The verified AWS portal ran five Compose services on EC2 and showed two model versions and Edge capture images from the fork's buckets. It did not run MLflow or training. The [rebuild-on-demand guide](docs/portal-bajo-demanda.md) explains the tested `up` / `down --yes` flow. Each run creates a new EC2 and temporary public IP; `down --yes` terminates the instance and deletes its EBS volume while retaining S3, IAM, the security group, and the budget. See the [migration record](docs/migracion-fork-aws.md) for the verification details.

## Architecture

![Animated architecture of the image classification pipeline, from DVC and model training through Edge inference, S3, and the React portal](docs/architecture/cat_dog_architecture.gif)

The [editable diagram](docs/architecture/cat_dog_architecture.drawio) is available in draw.io format.

The data path is DVC and MLflow → selected PyTorch model → ONNX INT8 → local Edge capture and inference → image/event pair in S3 → `ml-api` → React portal. The portal's annotation functions use the Node API, MariaDB, and MinIO. The original P1–P4 infrastructure and decisions remain documented in the [historical README](README-historico.md); account-specific information there may no longer describe this fork.

Main components: `app/` and `dvc.yaml` (data, training, evaluation, conversion), `edge/` (capture and inference), `models/` (version and hash registries), `backend/` and `frontend/` (portal), `scripts/aws/` (migration and deployment), and `docs/` and `reports/` (decisions and evidence).

## Technical requirements

The Edge environment uses Python 3.12 and pinned dependencies in [`edge/requirements.txt`](edge/requirements.txt), including ONNX Runtime. The portal uses Docker Compose, React/Vite, Node/Express, MariaDB, and MinIO. The pipeline uses Python, DVC, MLflow, PyTorch, and S3. Model binaries, local data, `.env`, and AWS credentials are kept out of Git; the model is verified against [`models/edge_registry.json`](models/edge_registry.json).

For the full project record, start with the [P4 evidence index](reports/p4/README.md), [model provenance](docs/p4/modelo-origen.md), [Edge event contract](docs/p4/contrato-evento-edge.md), [AWS migration](docs/migracion-fork-aws.md), and [historical README](README-historico.md). Some older reports contain the original team's AWS profiles, IP addresses, and object version IDs; the migration record identifies the destination account used by this fork.
