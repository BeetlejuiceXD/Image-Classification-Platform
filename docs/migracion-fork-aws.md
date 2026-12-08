# Migración del fork a una cuenta AWS propia

Este documento registra la instalación independiente de `BeetlejuiceXD/Proyecto04-MLOps` en la cuenta `738154461779`. El despliegue de octubre de 2026 descrito en `docs/p4/portal-aws.md` es evidencia histórica de la cuenta del equipo; sus IDs, IP y costos no describen la instalación nueva.

## Estado comprobado el 8 de diciembre de 2026

- `export-mlops.zip` contenía 1,549 objetos S3. Se verificaron sus 1,557 entradas de `SHA256SUMS` y se contrastaron tamaños/MD5/SHA-256 con los CSV, sin fallos.
- El importador revisado `scripts/aws/import_verified_export.sh` reutilizó el bucket DVC que había quedado vacío tras un intento inicial, creó los otros dos buckets y subió los datos a `738154461779`.
- DVC: 1,351 objetos, 489,065,432 B. Modelos: 8 objetos, 103,462,340 B. Capturas históricas: 190 objetos (95 pares), 4,404,241 B. La verificación del destino coincidió en los tres conteos y tamaños.
- Los cuatro modelos citados por `models/registry.json` y `models/edge_registry.json` se descargaron del destino por sus nuevos `VersionId`; sus SHA-256 coinciden.
- Los tres buckets tienen bloqueo público en sus cuatro opciones, versionado habilitado y cifrado SSE-S3 (`AES256`).
- `.dvc/config` apunta al bucket propio. `dvc pull -r prod` recuperó datos y `mlflow-store`; `dvc status -c -r prod` reportó `Cache and remote 'prod' are in sync.`
- Edge local: el ONNX verificó su SHA-256 y clasificó la imagen de referencia como `dog` (0.988). Una captura nueva se envió a `mlops-p4-edge-captures-738154461779`; el evento S3 coincide exactamente con el evento local y la imagen existe.
- Portal EC2: **pendiente**. El permission set llamado `AdministratorAccess` permite S3, pero AWS negó `ec2:DescribeVpcs`, `iam:GetRole` y `budgets:ViewBudget`; el nombre no implica que tenga la política administrada por AWS del mismo nombre.

El importador del ZIP de Karen se conservó como referencia. El de este fork protege los buckets existentes y actualiza los registros únicamente después de verificar los bytes de los modelos. La cuenta origen de Karen no se modificó.

## Alcance real

El portal AWS que se usó en P4 se creó con `scripts/aws/portal-infra.sh` y AWS CLI. El Terraform del repositorio nunca se aplicó a ese portal. La EC2 sirve `frontend`, `backend`, MariaDB, MinIO y `ml-api`; MLflow y entrenamiento no corren en esa EC2. La captura edge corre en una computadora aparte y escribe a S3.

## Datos entregados por Karen

La exportación verificada llegó por un canal privado. No se transfirieron access keys, sesiones SSO, contraseñas, tokens ni el `.env` de la instancia.

| Origen | Qué conservar | Comprobación |
|---|---|---|
| `mlops-p2-dvc-cache-222629887955` | Todos los objetos requeridos por `.dvc`, `dvc.lock` y `mlflow-store.dvc` | `dvc pull -r prod` en un clon limpio |
| `mlops-p3-models-222629887955` | Paquetes de `models/releases/` y `models/edge/`, incluidos el ONNX y las versiones exactas que citan los registros | SHA-256 de `models/registry.json` y `models/edge_registry.json` |
| `mlops-p4-edge-captures-222629887955` | Eventos e imágenes `edge-captures/v1/`, si se quieren conservar las capturas históricas | Mismos IDs y pares imagen/evento en bucket destino |
| EC2 y IAM | Configuración efectiva del rol de instancia, security group, SSM, presupuesto y pasos de despliegue | Portal nuevo consulta los buckets propios |

Pedir también el tamaño y cantidad de objetos por bucket, cifrado/KMS si aplica, configuración de versionado y bloqueo público, y si existe material de MLflow que no esté completo en DVC. Confirmar si el Release privado de GitHub `p4-int8-1.0.0` se utilizará como fuente alternativa del ONNX.

## Orden de ejecución

1. Confirmar el Account ID propio con `aws sts get-caller-identity --profile <perfil-propio>` y la región `us-east-1`. No usar perfiles de Karen como destino.
2. Crear alertas de presupuesto y revisar el costo esperado antes de crear EC2, EBS o IPv4 pública.
3. Crear tres buckets privados propios, con acceso público bloqueado, cifrado y versionado. Elegir nombres únicos; registrar la correspondencia origen → destino.
4. Copiar primero DVC y modelos. S3 asigna **nuevos VersionId** en el destino. Copiar las versiones fuente concretas que citan los registros, no asumir que la versión más reciente es la correcta. Después ejecutar `python3 scripts/aws/rebind_model_registries.py --profile <perfil-propio> --account-id <id-propio> --bucket <bucket-modelos-propio>`: descarga cada objeto destino, verifica SHA-256 y lee su nuevo VersionId. Repetir con `--write` para actualizar `models/registry.json` y `models/edge_registry.json` solo cuando todo coincida. Revisar `git diff`.
5. Cambiar el remote `prod` de `.dvc/config` al bucket propio. Validar `dvc pull` en un clon limpio. Conservar los registros históricos en `reports/` y documentación de la entrega original como evidencia.
6. Configurar `EDGE_CAPTURES_BUCKET` en `.env` y el bucket/perfil en `edge/config.yaml` (ignorado por Git). Dar al perfil del edge permisos mínimos de escritura y lectura sobre el prefijo de capturas. Probar una captura nueva y `retry --pending`.
7. Crear el portal en la cuenta propia con `scripts/aws/portal-infra.sh`, pasando `EXPECTED_ACCOUNT_ID`, `MODELS_BUCKET`, `EDGE_CAPTURES_BUCKET`, `ALLOWED_CIDRS` y `BUDGET_EMAIL`. Revisar la política generada antes de ejecutar el script. Desplegar el **fork** en la EC2 y verificar que `ml-api` use el rol de instancia, sin perfil SSO ni claves.
8. Probar el portal con los modelos y capturas propios. Documentar URL, procedimiento para encender/apagar, presupuesto y resultados, sin publicar secretos ni URL prefirmadas.
9. Si se quiere habilitar la compuerta PROD de GitHub Actions, crear un rol OIDC nuevo que confíe exclusivamente en este fork y configurar `AWS_ROLE_ARN` en el fork. El módulo `terraform/bootstrap/github-oidc` exige ahora el bucket DVC propio y el prefijo OIDC del fork; comprobar los IDs inmutables de GitHub antes de aplicarlo. El workflow solo intenta OIDC en este fork y omite la prueba mientras falte `AWS_ROLE_ARN`.

## Bloqueos actuales

- Falta acceso EC2, IAM y Budgets para desplegar el portal. Agregar la política administrada por AWS `AdministratorAccess` al permission set temporal o conceder esas acciones de forma acotada. El rol se revisará con STS y consultas de solo lectura antes de crear recursos.
- Falta publicar los cambios en el fork y confirmar su visibilidad. `gh auth status` reportó sesión inválida; `git ls-remote origin` sí funcionó, pero aún no se probó escritura.
- Falta presupuesto, EC2, rol de instancia, despliegue del fork y prueba del portal. El acceso inicial será solo desde la IP del propietario.

El portal histórico usa HTTP con basic auth. Antes de publicar una URL de demostración abierta al público, definir HTTPS o restringir el acceso por IP. La URL, IP y credenciales del despliegue original no se reutilizan.
