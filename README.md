# Monitoring — imagen base de New Relic (Java APM)

Este repositorio **no levanta ningún stack de monitoreo**. Con New Relic el
modelo es *push a SaaS*: cada servicio lleva adentro un **agente Java APM** que
envía métricas, trazas y logs a la nube de New Relic.

Lo que vive acá es el **template compartido**: una **imagen Docker base** que ya
trae el agente instalado y configurado, más el `newrelic.yml` baseline. El resto
de los servicios (`Assets`, `Snippets`, `Language`, `Permissions`) la
**importan con `FROM`** y quedan monitoreados sin tocar su código.

```
                        ┌─────────────────────────────┐
                        │   New Relic (SaaS, la nube)  │
                        │  APM · métricas · trazas ·   │
                        │  logs · dashboards · alertas │
                        └──────────────▲──────────────┘
                                       │  push (HTTPS, con license key)
          ┌────────────┬──────────────┼──────────────┬────────────┐
   ┌──────────┐ ┌──────────┐  ┌──────────┐    ┌─────────────┐
   │  Assets  │ │ Snippets │  │ Language │    │ Permissions │
   └──────────┘ └──────────┘  └──────────┘    └─────────────┘
          └──── todos hacen FROM newrelic-jvm-base ────┘
```

## Qué hay en este repo

| Archivo         | Rol                                                                 |
|-----------------|---------------------------------------------------------------------|
| `Dockerfile`    | Construye la imagen base compartida con el agente ya enganchado.    |
| `newrelic.yml`  | Configuración baseline del agente (común a todos los servicios).    |
| `.env.example`  | Plantilla de las variables de entorno (la license key es secreta).  |
| `.github/workflows/cd.yml` | CD: publica la imagen base a GHCR.                       |
| `alerts/`       | Alertas de New Relic como código (Terraform).                       |
| `dashboards/`   | Dashboard de New Relic como código (Terraform) + JSON importable.   |
| `service-levels/` | SLOs de disponibilidad y latencia de la API (Terraform).          |
| `synthetics/`   | Monitores sintéticos: ping y flujo CRUD con Auth0 (Terraform).      |
| `docs/plan.md`  | Decisión de arquitectura (por qué New Relic y no Grafana).          |

## Cómo funciona

La imagen base usa dos mecanismos para que cualquier servicio derivado quede
instrumentado **sin cambiar su código ni su `ENTRYPOINT`**:

1. Copia `newrelic.jar` a `/opt/newrelic/` dentro de la imagen.
2. Define `JAVA_TOOL_OPTIONS=-javaagent:/opt/newrelic/newrelic.jar`. La JVM lee
   esa variable al arrancar y carga el agente automáticamente, sea cual sea el
   comando con el que se inicie el servicio.

Además trae `curl` (instalado explícito, sin paquetes recomendados): los
healthchecks de Docker Swarm de `snippet-searcher-infra` ejecutan
`curl -fsS http://localhost:8080/actuator/health/liveness` dentro de cada
servicio derivado. Los servicios lo toman cuando se reconstruyen sobre
`:latest` (su próximo build), así que esta imagen se publica antes de activar
esos healthchecks.

La config que **varía por servicio o es secreta** se pasa por variable de
entorno, que siempre gana sobre el `newrelic.yml`:

| Variable                 | Qué es                                            | Dónde se setea              |
|--------------------------|---------------------------------------------------|-----------------------------|
| `NEW_RELIC_LICENSE_KEY`  | Secreto de la cuenta New Relic                    | Runtime / secret de CI      |
| `NEW_RELIC_APP_NAME`     | Nombre del servicio en la UI (distinto por micro y ambiente) | `docker-stack.yml` de infra |
| `NEW_RELIC_LABELS`       | `environment:<env>;service:<svc>`                 | `docker-stack.yml` de infra |
| `NEW_RELIC_ENVIRONMENT`  | Selecciona una *sección* de `newrelic.yml` (`development`/`test`/`staging`/`production`). **No** etiqueta el ambiente; no usarlo para eso | No setear |

## Logs con contexto (request id)

`newrelic.yml` activa `application_logging.forwarding.context_data.enabled`: las
claves del MDC de SLF4J/Logback (p. ej. `requestId`, que Snippets pone con el
`X-Request-ID` de nginx) viajan como atributos de cada `Log` en New Relic. Así
se filtra `SELECT * FROM Log WHERE requestId = '<id>'`. Hay que redeployar las
imágenes para que tomen el cambio.

## Construir y publicar la imagen base

```bash
# Build local
docker build -t newrelic-jvm-base:21 .

# Publicar al registry para que los otros repos la puedan importar
docker tag newrelic-jvm-base:21 ghcr.io/<tu-org>/newrelic-jvm-base:21
docker push ghcr.io/<tu-org>/newrelic-jvm-base:21
```

> Para builds reproducibles, fijá la versión del agente en lugar de `current`:
> `docker build --build-arg NEW_RELIC_AGENT_VERSION=8.25.0 -t newrelic-jvm-base:21 .`

## Cómo instrumentar un servicio (lo que hace cada repo)

En el `Dockerfile` del servicio, cambiá la imagen base por la nuestra:

```dockerfile
# ---- Build stage ---- NO se toca: necesita JDK para compilar.
FROM eclipse-temurin:21-jdk AS build
# ... (build del servicio, sin cambios)

# ---- Run stage ---- SOLO acá va la imagen base de Monitoring.
# Antes:  FROM eclipse-temurin:21-jre
FROM ghcr.io/tp1-2-ingsis/monitoring-config:latest
WORKDIR /app
COPY --from=build /workspace/build/libs/*.jar app.jar

EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
# No hace falta -javaagent: ya viene en JAVA_TOOL_OPTIONS de la imagen base.
```

> **Error común:** si cambiás también el `FROM` del *build stage*, Gradle falla
> con `Cannot find a Java installation ... languageVersion=21`. La imagen base
> es un **JRE** (no tiene compilador). El agente solo debe ir en el run stage.

Y en el `docker-compose.yml`:

```yaml
services:
  assets:
    build: .
    environment:
      - NEW_RELIC_LICENSE_KEY=${NEW_RELIC_LICENSE_KEY}  # desde .env / secret
      - NEW_RELIC_APP_NAME=assets
```

Eso es todo: ~3 líneas por servicio, cero cambios de código.

## Verificar que funciona

1. Arrancá el servicio y mandale **al menos dos requests**.
2. Esperá 2–3 minutos.
3. Debería aparecer en New Relic → **APM & services** con el nombre de
   `NEW_RELIC_APP_NAME`, mostrando latencia HTTP, consultas JPA/Postgres,
   errores y métricas de JVM.

Si no aparece nada tras cinco minutos, revisá los logs del contenedor (el agente
escribe a STDOUT) y confirmá que la license key llegó.

## Publicar la imagen (CD)

El workflow `.github/workflows/cd.yml` publica la imagen base a GHCR, siguiendo
el mismo patrón que el CD de `Assets`:

- Se dispara en push a `main`, en tags `v*`, o manualmente (`workflow_dispatch`).
- Login a GHCR con el `GITHUB_TOKEN` del repo.
- `docker/build-push-action` construye y pushea.
- Tags: siempre `:latest`; si el push es un tag `vX.Y.Z`, también publica `:X.Y.Z`
  para que los servicios puedan fijar una versión concreta.

No hay pasos de Gradle/`bootJar` como en Assets: este repo solo construye la
imagen base, no compila una app.

## Alertas (New Relic como código)

Definidas con Terraform en `alerts/main.tf`: **una policy por ambiente**
(`snippet-searcher (<env>) - alertas`) con estas condiciones. Todas filtran por
ambiente (`appName LIKE '%(<env>)'` para APM/Redis, `environment = '<env>'` para
hosts, `monitorName LIKE 'snippet-searcher (<env>) -%'` para Synthetics).

| # | Condición | Fuente | Umbral (variable, default) |
|---|-----------|--------|----------------------------|
| 1 | Exceso de respuestas 5xx | `Transaction` | `fivexx_threshold` = 5 en 5 min |
| 2 | Error rate alto | `Transaction` | `error_rate_threshold_pct` = 5 % en 5 min |
| 3 | Latencia p95 alta | `Transaction` | 2 s en 5 min |
| 4 | Latencia p99 alta | `Transaction` | `p99_threshold_seconds` = 5 s en 5 min |
| 5 | Redis: memoria alta | `RedisSaturation.memoryUsedRatio` | `redis_memory_ratio_threshold` = 0.8 en 5 min |
| 6 | Redis: tareas pendientes | `RedisSaturation.tasksPending` | `tasks_pending_threshold` = 100 en 10 min |
| 7 | Host: CPU alta | `SystemSample.cpuPercent` | `host_cpu_threshold_pct` = 85 en 10 min |
| 8 | Host: memoria alta | `SystemSample` (usada / total) | `host_memory_threshold_pct` = 90 en 10 min |
| 9 | Host: disco alto | `StorageSample.diskUsedPercent` | `disk_threshold_pct` = 85 en 10 min |
| 10 | Synthetics: chequeo fallido | `SyntheticCheck`, `result = 'FAILED'` | cualquier falla en 15 min |
| 11 | Servicio caido (sin senal) | `Metric`, `Memory/Heap/Used` por `appName` | sin datos durante `service_down_after_seconds` = 300 |
| 12 | Contenedor caido (sin contenedores running) | `ContainerSample`, `state = 'running'` por servicio de Swarm | sin datos durante `container_down_after_seconds` = 300 |

Cada condición lleva una `description` con la acción a seguir. Las condiciones
5 y 6 usan el evento custom `RedisSaturation` (lo publica `snippet-service` cada
30 s); 7–9 requieren el agente de infraestructura en cada VM con los atributos
custom `environment` y `project: snippet-searcher`; 10 requiere aplicar
`synthetics/`.

Aplicar (**un workspace por ambiente**, ver el aviso de abajo):

```bash
cd alerts
export TF_VAR_account_id=1234567
export TF_VAR_api_key=NRAK-xxxx        # User API key, NO la license key
terraform init

terraform workspace new prod           # la primera vez; después: terraform workspace select prod
terraform apply -var 'environment=prod'

terraform workspace new dev
terraform apply -var 'environment=dev'
```

Los umbrales son variables y se ajustan sin tocar el código (ver
`alerts/terraform.tfvars.example`). Para recibir mails: `notification_emails`.

> **Aviso: un state local por módulo.** Cada carpeta (`alerts/`, `dashboards/`,
> `service-levels/`, `synthetics/`) guarda **un único** state local. Si aplicás
> `environment=prod` y después `environment=dev` en la misma carpeta y el mismo
> workspace, Terraform ve que `dev` es un cambio sobre los mismos recursos y
> **destruye/reemplaza los de prod**. Usá siempre `terraform workspace new <env>`
> / `terraform workspace select <env>` antes de cada `apply` (el state de cada
> workspace queda en `terraform.tfstate.d/<env>/`, gitignorado). Antes de aplicar,
> confirmá con `terraform workspace show` y revisá el `plan`. Como el state es
> local, **quien aplica guarda el state**: si otra persona aplica con otra copia
> del repo, no ve lo ya creado y duplica recursos.

## Service levels (SLOs)

`service-levels/` crea dos *service levels* sobre la APM `snippet-service (<env>)`
(la entidad se busca con un data source `newrelic_entity`, así que el servicio
tiene que haber reportado al menos una vez):

| Resource | SLI | Objetivo |
|----------|-----|----------|
| `newrelic_service_level.availability` | válidas = `Transaction` web; malas = `(http.statusCode >= 500 OR numeric(httpResponseCode) >= 500)` | 99 % en 7 días móviles |
| `newrelic_service_level.latency` | válidas = `Transaction` web; buenas = `duration < 1` (s) | 95 % en 7 días móviles |

Variables: `account_id` (obligatoria), `api_key` (obligatoria, sensible),
`region` (`US`), `environment` (`prod`).

```bash
cd service-levels
export TF_VAR_account_id=1234567
export TF_VAR_api_key=NRAK-xxxx
terraform init
terraform workspace new prod           # la primera vez; después: terraform workspace select prod
terraform apply -var 'environment=prod'
terraform workspace new dev
terraform apply -var 'environment=dev'
```

> El status HTTP es `http.statusCode` (entero) en el agente Java >= 8.0 y
> `httpResponseCode` (string) en los anteriores. Todos los filtros de 5xx (este
> módulo, la alerta 1 y el dashboard) usan `(http.statusCode >= 500 OR numeric(httpResponseCode) >= 500)`, que cubre ambos;
> confirmar cuál tiene realmente la cuenta con
> `SELECT http.statusCode, httpResponseCode FROM Transaction LIMIT 5`.

## Synthetics

`synthetics/` crea, por ambiente:

| Resource | Qué hace |
|----------|----------|
| `newrelic_synthetics_monitor.ping` | monitor SIMPLE `snippet-searcher (<env>) - ping`: GET a `<base_url>/api/actuator/health/readiness` |
| `newrelic_synthetics_secure_credential.auth0_client_id` / `.auth0_client_secret` | claves `SNIPPET_SEARCHER_<ENV>_AUTH0_CLIENT_ID` / `_SECRET` (el script las lee con `$secure`) |
| `newrelic_synthetics_script_monitor.crud` | monitor SCRIPT_API (`NODE_API` 22.20.0) `snippet-searcher (<env>) - crud`, script en `synthetics/crud.js` |

El ping consulta la readiness de `snippet-service` a través de nginx: falla si el
sitio no responde (DNS, TLS, proxy) o si `snippet-service` no puede atender
(su base o Redis caídos: Actuator responde 503). No mira la UI ni los servicios
internos (la readiness no incluye dependencias HTTP, para no propagar fallas);
eso lo cubre el CRUD. Requiere imágenes de `snippet-service` con Actuator
(`/actuator/health/readiness`): aplicar este cambio después de desplegarlas en
el ambiente, o el ping fallará y disparará la alerta 10.

El script CRUD pide un token a `https://<auth0_domain>/oauth/token`
(`client_credentials` + `audience`) y llama a la API como un cliente
machine-to-machine: `POST <base_url>/api/snippets` (espera **201**, body
`{name, description, language: "printscript", version: "1.1", content: "println(1);"}`),
`GET /api/snippets/{id}` (**200**), `DELETE /api/snippets/{id}` (**204**). Cada
paso hace `assert` con un mensaje claro y el DELETE se intenta siempre.

Requisitos en Auth0: una aplicación **Machine to Machine** autorizada sobre la API
cuyo identifier es `AUTH0_AUDIENCE`. `snippet-service` valida firma, issuer y
audience y usa el `sub` (`<client_id>@clients`) como id de usuario; no pide
scopes ni claims extra. El usuario máquina es dueño de sus snippets, así que el
chequeo no toca datos de personas.

Variables: `account_id`, `api_key` (sensible), `base_url`, `auth0_domain`,
`auth0_audience`, `auth0_client_id`, `auth0_client_secret` (sensible) son
obligatorias; `region` (`US`), `environment` (`prod`), `locations`
(`["SA_EAST_1"]`, sin prefijo `AWS_`), `ping_period` (`EVERY_5_MINUTES`),
`crud_period` (`EVERY_6_HOURS`) son opcionales. Los chequeos con script cuentan
contra el presupuesto mensual de checks de Synthetics de la cuenta; los ping son
más baratos, por eso el CRUD va espaciado.

```bash
cd synthetics
cp terraform.tfvars.example prod.tfvars   # completar (gitignorado); idem dev.tfvars
export TF_VAR_api_key=NRAK-xxxx
export TF_VAR_auth0_client_secret=xxxx
terraform init
terraform workspace new prod              # la primera vez; después: terraform workspace select prod
terraform apply -var-file=prod.tfvars -var 'environment=prod'
terraform workspace new dev
terraform apply -var-file=dev.tfvars -var 'environment=dev'
```

## Convención de nombres y ambientes

Dev y prod reportan a la **misma cuenta** de New Relic. Para no mezclarlos,
`snippet-searcher-infra/docker-stack.yml` setea en cada servicio Java:

- `NEW_RELIC_APP_NAME="<servicio> (${NR_ENV})"`, p. ej. `snippet-service (prod)`,
  `language-worker (dev)`. Servicios: `snippet-service`, `language-service`,
  `language-worker`, `permission-service`, `assets-service`.
- `NEW_RELIC_LABELS="environment:${NR_ENV};service:<servicio>"` (en los eventos
  aparecen como `label.environment` / `label.service`).

`NR_ENV` (`dev` o `prod`) se define en el `.env` de cada VM. El dashboard y las
alertas filtran por el sufijo `(<env>)` del `appName`.

## Dashboard (New Relic como código)

`dashboards/` contiene el dashboard **"Snippet Searcher - Observabilidad"**, con
filtro de ambiente (variable `env`: prod / dev / local / all) y 6 páginas, 40
widgets (NRQL sobre `Transaction`, `TransactionError`, `Metric`, `Span`, `Log`,
`RedisSaturation`, `SystemSample`, `StorageSample` y `ContainerSample`):

| Página | Widgets |
|--------|---------|
| Overview | throughput, error rate y p95 (billboards y series por servicio), tabla resumen por servicio, top errores |
| Latency y transacciones lentas | slowest transactions por p95, duración promedio por transacción, histograma, percentiles p50/95/99, status HTTP |
| JVM | heap usado/committed, GC por colector, CPU, heap actual |
| Llamadas externas | tiempo y cantidad de llamadas externas por servicio, spans HTTP salientes por host, `External/*/all` |
| Worker y Redis | throughput/duración/errores de transacciones de `language-worker`, heap, métricas Redis, logs por nivel y WARN/ERROR |
| Saturación | memoria de Redis (ratio y usado vs max), largo de los streams y pendientes (`RedisSaturation`), CPU / memoria / disco del host (`SystemSample`, `StorageSample`), memoria por contenedor (`ContainerSample`) |

Hay dos formas equivalentes (mismo contenido; si cambiás una, cambiá la otra):

**A. Importar el JSON por la UI** (no requiere API key):
1. En `dashboards/snippet-searcher.json` el account id es el placeholder
   `1234567`. Reemplazalo por el tuyo:
   `sed -i 's/1234567/<TU_ACCOUNT_ID>/g' dashboards/snippet-searcher.json`
2. New Relic → *Dashboards* → *Import dashboard* → pegar el JSON → elegir la cuenta.

**B. Terraform** (`newrelic_one_dashboard`), con una **User API key** (`NRAK-...`,
no la license key) y el account id:
```bash
cd dashboards
export TF_VAR_account_id=<TU_ACCOUNT_ID>
export TF_VAR_api_key=NRAK-xxxx
terraform init && terraform apply
```
(o `terraform.tfvars`, ver `terraform.tfvars.example`). El dashboard es **uno solo**
para todos los ambientes (filtra con la variable `env`), así que no hace falta un
workspace por ambiente.

Limitaciones conocidas:
- El worker procesa streams de Redis en un hilo propio: el agente **no** crea
  Transactions para eso salvo que se instrumente (p. ej. `@Trace(dispatcher = true)`
  en el repo `Language`). Hasta entonces, los widgets de Transaction de la página
  del worker salen vacíos; los de JVM, logs y Redis sí aplican.
- Los nombres de métricas JVM/GC/Redis (`Memory/Heap/Used`, `GC/*`,
  `Datastore/operation/Redis/*`, `External/*/all`) y los atributos de `Span` se
  basan en la convención del agente Java y **no se verificaron contra datos reales**.

## Procedimiento: monitorear un servicio nuevo (paso a paso)

Probado con `Assets` como piloto. Repetir para `Snippets`, `Language` y
`Permissions` cambiando el nombre del servicio.

### 1. Cuenta y license key (una sola vez)

1. Crear la cuenta en New Relic (free tier) y anotar la **región** (US o EU).
2. Ir a *API keys* y copiar la key de tipo **"INGEST - LICENSE"** (no la
   `NRAK-...` de usuario, que es solo para Terraform/NerdGraph).
3. Si la cuenta es **EU**, agregar `NEW_RELIC_HOST=collector.eu01.nr-data.net`.

### 2. Instrumentar el servicio

1. `FROM` del **run stage** apuntando a la imagen base (ver sección anterior).
2. Crear `.env` en el repo del servicio (gitignorado) con:
   ```
   NEW_RELIC_LICENSE_KEY=<license key de ingesta>
   NEW_RELIC_APP_NAME=<nombre del servicio, único>
   ```
3. En su `docker-compose.yml`, servicio de la app:
   ```yaml
   environment:
     - NEW_RELIC_LICENSE_KEY=${NEW_RELIC_LICENSE_KEY}
     - NEW_RELIC_APP_NAME=<nombre del servicio>
   ```
4. `docker compose up -d --build`.

### 3. Verificar que reporta

```bash
docker compose logs -f <servicio> | grep -i newrelic
```

- Correcto: el agente conecta y deja de reintentar.
- `license_key is empty`: la variable no llegó al contenedor. Revisar `.env` y
  `docker compose config | grep NEW_RELIC`.
- `LicenseException` y `reconnecting` en bucle: la key es inválida o del tipo
  equivocado (debe ser la de ingesta, ~40 caracteres) o la cuenta es EU.

Mandar al menos 2 requests y esperar 2–3 minutos: el servicio aparece en
*APM & services*.

### 4. Crear las alertas en la UI

*Alerts → Alert conditions → New alert condition → NRQL*. Crear una **policy**
`<servicio> - alertas` y en ella estas condiciones. Reemplazar `assets` por el
`NEW_RELIC_APP_NAME` del servicio.

| # | Condición | Query NRQL | Umbral |
|---|-----------|------------|--------|
| 1 | Exceso de 5xx | `SELECT count(*) FROM Transaction WHERE appName = 'assets' AND (http.statusCode >= 500 OR numeric(httpResponseCode) >= 500)` | `above 5` por 5 min |
| 2 | Error rate alto | `SELECT percentage(count(*), WHERE error IS true) FROM Transaction WHERE appName = 'assets'` | `above 5` (%) por 5 min |
| 3 | Latencia p95 alta | `SELECT percentile(duration, 95) FROM Transaction WHERE appName = 'assets' AND transactionType = 'Web'` | `above 2` (s) por 5 min |
| 4 | Servicio caído | `SELECT count(*) FROM Transaction WHERE appName = 'assets'` | ver abajo |

**Condición 4 (servicio caído / pérdida de señal).** Sin ella, apagar el
servicio no dispara nada: el modelo es *push*, y sin tráfico no hay errores ni
latencia que superen un umbral. En *Condition settings → Signal loss* activar
*Open a new incident when a signal is lost* con un tiempo de **5 minutos**.
Las alertas 1–3 solo evalúan datos que llegan **después** de crearlas.

### 5. Probar que las alertas funcionan

Con las condiciones ya creadas, provocar 5xx reales sin tocar código. En
`Assets`, `POST /v1/assets/{id}` falla si Azurite está apagado:

```bash
docker compose stop azurite

# En paralelo: cada request espera ~30–60 s por los reintentos del SDK de Azure
# antes de devolver 500, así que de a uno no se acumulan dentro de la ventana.
for i in (seq 1 12)        # fish; en bash: for i in $(seq 1 12); do ... & done
  curl -s -o /dev/null --max-time 600 -w "status=%{http_code} tiempo=%{time_total}s\n" \
    -X POST -H "Content-Type: text/plain" --data hola \
    http://localhost:8080/v1/assets/(uuidgen) &
end
wait

docker compose start azurite   # al terminar
```

Esperado: los 12 devuelven `500` con un spike de latencia. En New Relic:

- *APM → servicio → Summary / Errors*: sube el tiempo de respuesta y el error rate.
- *Query your data*:
  `SELECT count(*) FROM Transaction WHERE appName = 'assets' AND (http.statusCode >= 500 OR numeric(httpResponseCode) >= 500) SINCE 30 minutes ago TIMESERIES`
- *Alerts → Issues & activity*: aparece el incidente de la alerta 1 (y la 3 si
  el p95 supera 2 s).

Para probar la alerta 4, bajar el servicio (`docker compose stop <servicio>`) y
esperar más que el tiempo de pérdida de señal.

### Qué esperar al bajar, levantar o redeployar

- Un servicio apagado **no se muestra como error**: simplemente dejan de llegar
  datos y la app queda sin reportar. Solo la condición 4 lo detecta.
- Al levantarlo de nuevo, el agente se reconecta solo con el mismo
  `NEW_RELIC_APP_NAME`: los datos siguen en la misma app, sin duplicados.
- El hostname es el ID del contenedor, así que cada recreate aparece como una
  instancia nueva y la anterior queda sin datos.
- El arranque de la JVM muestra unos segundos de latencia alta; New Relic no
  registra los deploys automáticamente.

## Notas de seguridad
- La **license key nunca va al repo**. Vive en `.env` (gitignorado) en local y
  como *secret* del pipeline en CI/CD.
- `record_sql` está en `obfuscated` en el `newrelic.yml`: no se envían valores
  crudos de las consultas.

## Referencias

- [Instalar el agente Java en Docker](https://docs.newrelic.com/docs/apm/agents/java-agent/additional-installation/install-new-relic-java-agent-docker/)
- [Configuración del agente Java](https://docs.newrelic.com/docs/apm/agents/java-agent/configuration/java-agent-configuration-config-file/)

_El contenido de las referencias de New Relic fue reformulado por cumplimiento de licencias._
# monitoring-config
