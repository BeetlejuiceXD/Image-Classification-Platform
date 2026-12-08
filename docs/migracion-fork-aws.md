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
- El usuario agregó la política administrada por AWS `AdministratorAccess` a su permission set y reprovisionó la cuenta. Las consultas de EC2, IAM y Budgets respondieron con el perfil `mlops-admin` de `738154461779`.
- Portal: presupuesto `mlops-p4-portal-mensual` de USD 10 con avisos al correo privado indicado por el propietario; EC2 `i-0a031a594282f40c8` (`t3.medium`) en `us-east-1`; rol `mlops-p4-portal-role`; security group `sg-03af5484e47ffbaa1` con entrada TCP 80 únicamente desde la IP `/32` actual del propietario y sin SSH.
- El fork (commit `e2b8366`) se clonó y desplegó en la EC2. Los cinco servicios de Compose quedaron `Up`, MariaDB `healthy`, y `ml-api` tomó credenciales del rol de instancia. Desde la red del propietario, la URL devolvió `401` sin autenticación. Dentro de la EC2, con autenticación, `/`, `/api/health`, `/ml-api/health`, `/ml-api/models` y `/ml-api/edge/captures?limit=2` devolvieron `200`. La API publicó 2 versiones de modelo y 96 capturas; la primera fue la captura nueva enviada por este fork. Su imagen prefirmada se descargó con HTTP 200 como JPEG.
- El perfil operativo apagó y volvió a encender la EC2; la Elastic IP se conservó y el portal volvió a devolver `401` sin autenticación. `ml-api` tardó más que el frontend en iniciar, pero `/ml-api/health` volvió a `200`. Después la EC2 se dejó `stopped` para detener el cargo de cómputo.
- La app Edge local, usando `mlops-p4-owner`, clasificó otra imagen como `dog` (0.9875) y envió una captura nueva (`bf28aa3c-62d0-4ed0-804f-7b971044498a`) al bucket propio. Se comprobó el objeto JSON en S3 con SSE-S3; la próxima vez que se encienda el portal aparecerá también en Capturas Edge.
- El permission set `MLOpsP4Portal` quedó asignado a `heri`. El perfil local `mlops-p4-owner` asumió ese rol y pudo consultar EC2, listar capturas y enviar un comando SSM. La política acotada está en `scripts/aws/portal-permission-set-policy.json`; permite operar esa instancia y su security group, escribir capturas Edge y leer modelos.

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

## Pendiente para cerrar la migración

- La alerta de presupuesto informa, pero no detiene el gasto automáticamente. Mantener la instancia apagada entre demostraciones.
- Para uso diario, seleccionar `MLOpsP4Portal` en vez de `AdministratorAccess`. El propietario conserva el acceso de administración de su cuenta para futuras tareas de infraestructura.

El fork público ya contiene la migración S3 en `main` (commit `e2b8366`), publicada mediante `git push` y comprobada con una petición HTTP a GitHub.

El portal histórico usa HTTP con basic auth. Antes de publicar una URL de demostración abierta al público, definir HTTPS o restringir el acceso por IP. La URL, IP y credenciales del despliegue original no se reutilizan.

## Operar esta instalación

El portal propio usa la Elastic IP `3.222.27.110`; su URL es `http://3.222.27.110/`. El grupo de seguridad solo admite la IP actual del propietario. Si cambia de red, actualizar esa regla antes de abrirlo. La contraseña se genera en la EC2 y se guarda únicamente en `/home/ec2-user/portal/.env`; verla desde una sesión privada de AWS Session Manager con `sudo grep '^PORTAL_PASSWORD=' /home/ec2-user/portal/.env`. El usuario del portal es `evaluador`. HTTP no cifra basic auth: usar la demo desde una red de confianza y no reutilizar esa contraseña.

Para actualizar la IP desde esta computadora: `AWS_PROFILE=mlops-p4-owner bash scripts/aws/portal-allow-ip.sh heri`. El script descubre la IP pública actual, añade la regla `/32` nueva y retira la anterior de `heri`.

```bash
aws sso login --profile mlops-p4-owner
aws ec2 start-instances --profile mlops-p4-owner --region us-east-1 --instance-ids i-0a031a594282f40c8
aws ec2 wait instance-running --profile mlops-p4-owner --region us-east-1 --instance-ids i-0a031a594282f40c8

# Al terminar la demostración:
aws ec2 stop-instances --profile mlops-p4-owner --region us-east-1 --instance-ids i-0a031a594282f40c8
aws ec2 wait instance-stopped --profile mlops-p4-owner --region us-east-1 --instance-ids i-0a031a594282f40c8
```

La alerta de USD 10 es un aviso, no un límite ni un apagado automático. El disco EBS y la IPv4 pública siguen generando cargos aunque la EC2 esté detenida.
