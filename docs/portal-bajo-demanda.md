# Portal AWS bajo demanda

Este fork puede recrear el portal P4 en la cuenta `738154461779` sin guardar una AMI privada. El código y la receta están en GitHub; los modelos y las capturas Edge permanecen en los buckets S3 de esta cuenta. La EC2 se crea desde Amazon Linux 2023, clona el fork, genera contraseñas nuevas y construye los cinco contenedores. La primera vez puede tardar varios minutos.

**Prueba real del 8 de diciembre de 2026:** se eliminó la EC2 anterior y su Elastic IP; `up` creó una EC2 nueva (`i-0524733a2e1875377`) con IP temporal. El script verificó con autenticación `/`, `/api/health`, `/ml-api/health`, `/ml-api/models` y `/ml-api/edge/captures?limit=1` con HTTP 200, y sin autenticación `/` con HTTP 401. Después, `down --yes` terminó la EC2 y eliminó su volumen `vol-04daf6894c259fb70`. `status` confirmó que no hay EC2 del portal ni Elastic IP, y los buckets de modelos y capturas siguen accesibles. Esta prueba confirma el arranque y las respuestas de la API; la navegación manual de una nueva sesión no se repitió.

## Preparación única en esta Mac

- Tener AWS CLI v2 y una sesión SSO de la cuenta en `~/.aws/config` llamada `mlops`, con el permission set `AdministratorAccess` asignado a `heri`. El script crea un perfil administrador **temporal** y lo borra al salir; no copia claves.
- Para entrar por Session Manager a una EC2 recreada, elegir `AdministratorAccess`. El permission set `MLOpsP4Portal` aún referencia el ID de la instancia anterior en su política SSM y no sirve para abrir una sesión en la nueva EC2.
- Mantener los buckets `mlops-p3-models-738154461779` y `mlops-p4-edge-captures-738154461779`. El primero alimenta Models; el segundo alimenta Capturas Edge. El bucket DVC `mlops-p2-dvc-cache-738154461779` permite `dvc pull` y reproducir los datos del proyecto.
- Conservar el presupuesto `mlops-p4-portal-mensual`. Si ya no existe, ejecutar el comando `up` con `BUDGET_EMAIL=<tu-correo>` para crear una alerta antes de la EC2. La alerta no es un límite de gasto.

## Crear y probar

Desde la raíz del fork, en macOS con Bash y Python 3:

```bash
bash scripts/aws/portal-demo.sh up
```

El script abre el login SSO si venció, comprueba el Account ID, detecta tu IP pública y permite solo esa IP en el puerto 80. Reutiliza el rol IAM y el security group existentes; crea una EC2 `t3.medium` con un disco gp3 de 30 GB y **sin Elastic IP reservada**. El arranque clona este fork y genera un `.env` privado en la EC2. El script espera a que el frontend, API, Models y Capturas Edge respondan correctamente, y muestra la URL `http://<ip-temporal>/`.

Antes de ejecutar `up`, los cambios del fork deben estar publicados en `main`: la EC2 clona GitHub. Mientras está encendida se cobran cómputo, disco y la IPv4 pública temporal; al ejecutar `down --yes`, esos tres recursos desaparecen. La URL cambia en cada recreación.

Para ver la contraseña, entra a AWS Console **con AdministratorAccess** → EC2 → Instances → selecciona `mlops-p4-portal` → Connect → Session Manager. Dentro de la sesión:

```bash
sudo sed -n 's/^PORTAL_PASSWORD=//p' /home/ec2-user/portal/.env
```

El usuario HTTP es `evaluador`. La contraseña cambia cada vez que se crea una EC2 nueva. No se guarda en Git. HTTP no cifra basic auth: usa una red de confianza y no reutilices esta contraseña. Al no reservar una Elastic IP, la URL también cambia en cada recreación.

Para consultar el estado:

```bash
bash scripts/aws/portal-demo.sh status
```

## Eliminar el cómputo y el disco

Después de grabar o mostrar la demo:

```bash
bash scripts/aws/portal-demo.sh down --yes
```

`down` comprueba la cuenta, el nombre de la EC2 y que su único disco esté marcado `DeleteOnTermination=true`. Si queda una Elastic IP del portal, comprueba que esté asociada a esa EC2 y la libera. Termina la EC2, espera a que desaparezcan la instancia y su disco, y conserva S3, IAM, security group y presupuesto. S3 sigue cobrando el almacenamiento usado, aunque el portal esté eliminado.

**Datos locales efímeros.** Cada EC2 nueva crea MariaDB y MinIO vacíos. Las anotaciones o imágenes que se guarden **dentro del portal** se perderán con `down`; los modelos y capturas Edge viven en S3 y se conservan. El propietario confirmó que solo necesita conservar estos últimos.

Una AMI privada también guardaría una instantánea del disco con costo continuo; una AMI pública de la máquina podría exponer datos y contraseñas. Este flujo reconstruye desde el fork y crea secretos nuevos.
