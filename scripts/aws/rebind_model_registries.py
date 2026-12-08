"""Verifica modelos copiados a otro bucket y actualiza sus rutas y VersionId.

Ejemplo: python3 scripts/aws/rebind_model_registries.py \
  --profile mlops-terraform --bucket mlops-p3-models-738154461779 --write

Sin --write solo comprueba los objetos. No copia datos ni crea recursos AWS.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[2]
REGISTRIES = (ROOT / "models/registry.json", ROOT / "models/edge_registry.json")


def aws(profile: str, *args: str) -> dict:
    result = subprocess.run(
        ["aws", *args, "--profile", profile, "--region", "us-east-1", "--output", "json"],
        check=True,
        capture_output=True,
        text=True,
    )
    return json.loads(result.stdout)


def split_s3_path(value: str) -> str:
    parsed = urlsplit(value)
    if parsed.scheme != "s3" or not parsed.netloc or not parsed.path.startswith("/"):
        raise ValueError(f"Ruta S3 no válida: {value}")
    return parsed.path.lstrip("/")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_object(profile: str, bucket: str, key: str, expected_sha: str) -> str:
    with tempfile.TemporaryDirectory(prefix="mlops-model-check-") as tmp:
        target = Path(tmp) / "object"
        result = aws(profile, "s3api", "get-object", "--bucket", bucket, "--key", key, str(target))
        actual_sha = sha256(target)
    if actual_sha != expected_sha:
        raise ValueError(f"SHA-256 incorrecto: s3://{bucket}/{key}: {actual_sha} != {expected_sha}")
    version_id = result.get("VersionId")
    if not version_id or version_id == "null":
        raise ValueError(f"Falta VersionId en s3://{bucket}/{key}; activa versionado antes de copiar")
    return version_id


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", required=True, help="Perfil AWS de la cuenta destino")
    parser.add_argument("--account-id", required=True, help="ID esperado de la cuenta destino")
    parser.add_argument("--bucket", required=True, help="Bucket de modelos en la cuenta destino")
    parser.add_argument("--write", action="store_true", help="Guarda los registros tras verificar todos los objetos")
    args = parser.parse_args()

    if not (args.account_id.isdigit() and len(args.account_id) == 12):
        parser.error("--account-id debe tener 12 dígitos")
    actual_account = aws(args.profile, "sts", "get-caller-identity")["Account"]
    if actual_account != args.account_id:
        raise SystemExit(f"Cuenta AWS equivocada: {actual_account}; se esperaba {args.account_id}")
    if not args.bucket.endswith(args.account_id):
        parser.error("El nombre del bucket debe terminar con el ID de la cuenta destino")

    pending: list[tuple[Path, dict]] = []
    for path in REGISTRIES:
        registry = json.loads(path.read_text(encoding="utf-8"))
        for version, entry in registry.items():
            for path_field, version_field, hash_field in (
                ("s3_path", "VersionId", "package_sha256" if "package_sha256" in entry else "sha256"),
                ("model_s3_path", "model_VersionId", "model_sha256"),
            ):
                if path_field not in entry:
                    continue
                key = split_s3_path(entry[path_field])
                new_version = verify_object(args.profile, args.bucket, key, entry[hash_field])
                entry[path_field] = f"s3://{args.bucket}/{key}"
                entry[version_field] = new_version
                print(f"OK {path.name} {version}: {key} (SHA-256 y VersionId verificados)")
        pending.append((path, registry))

    if args.write:
        for path, registry in pending:
            path.write_text(json.dumps(registry, indent=4, ensure_ascii=False) + "\n", encoding="utf-8")
        print("Registros actualizados. Revisa git diff antes de publicar.")
    else:
        print("Solo verificación; usa --write para actualizar los registros.")


if __name__ == "__main__":
    main()
