#############################################################################
# Alertas de New Relic como código (Terraform)
#############################################################################
# Define una policy con condiciones de alerta sobre APM (agente Java), el evento
# custom RedisSaturation, los samples del agente de infraestructura y Synthetics. Una policy por ambiente: las condiciones
# usan FACET appName sobre todas las apps "<servicio> (<env>)" (incluye language-worker).
#
# Requisitos:
#   - Terraform >= 1.5
#   - Variables de entorno o -var con:
#       NEW_RELIC_ACCOUNT_ID  -> TF_VAR_account_id
#       NEW_RELIC_API_KEY     -> User API key (NO la license key)
#
# Uso:
#   cd alerts
#   terraform init
#   terraform apply -var 'environment=prod'   # una policy por ambiente (dev | prod)
#############################################################################

terraform {
  required_version = ">= 1.5"
  required_providers {
    newrelic = {
      source  = "newrelic/newrelic"
      version = "~> 3.40"
    }
  }
}

provider "newrelic" {
  account_id = var.account_id
  api_key    = var.api_key
  region     = var.region
}

#############################################################################
# Variables
#############################################################################

variable "account_id" {
  description = "ID de la cuenta de New Relic."
  type        = number
}

variable "api_key" {
  description = "User API key de New Relic (NRAK-...). No es la license key."
  type        = string
  sensitive   = true
}

variable "region" {
  description = "Región de la cuenta: US o EU."
  type        = string
  default     = "US"
}

variable "environment" {
  description = "Ambiente a monitorear (sufijo del appName, NR_ENV): prod o dev."
  type        = string
  default     = "prod"
}

variable "fivexx_threshold" {
  description = "Cantidad de respuestas 5xx en la ventana que dispara la alerta (la 'X')."
  type        = number
  default     = 5
}

variable "error_rate_threshold_pct" {
  description = "Porcentaje de transacciones con error que dispara la alerta."
  type        = number
  default     = 5
}

variable "p99_threshold_seconds" {
  description = "Segundos de latencia p99 por encima de los cuales se dispara la alerta."
  type        = number
  default     = 5
}

variable "notification_emails" {
  description = "Emails que reciben las notificaciones de alerta."
  type        = list(string)
  default     = []
}

variable "redis_memory_ratio_threshold" {
  description = "Fraccion (0..1) de memoria usada de Redis (RedisSaturation.memoryUsedRatio) por encima de la cual se alerta (5 min)."
  type        = number
  default     = 0.8
}

variable "tasks_pending_threshold" {
  description = "Mensajes pendientes (sin ACK) en el grupo language-workers (tasksPending) por encima de los cuales se alerta (10 min)."
  type        = number
  default     = 100
}

variable "host_cpu_threshold_pct" {
  description = "CPU del host (%) por encima de la cual se alerta (10 min)."
  type        = number
  default     = 85
}

variable "host_memory_threshold_pct" {
  description = "Memoria usada del host (%) por encima de la cual se alerta (10 min)."
  type        = number
  default     = 90
}

variable "disk_threshold_pct" {
  description = "Disco usado (%) por encima del cual se alerta (10 min)."
  type        = number
  default     = 85
}

variable "service_down_after_seconds" {
  description = "Segundos sin metricas de la JVM de un servicio para considerarlo caido (loss of signal). Un deploy que reinicia la JVM corta la senal 1-3 min; bajar de 300 puede alertar en cada deploy."
  type        = number
  default     = 300
}

variable "container_down_after_seconds" {
  description = "Segundos sin ningun contenedor 'running' de un servicio del stack para considerarlo caido (loss of signal sobre ContainerSample). Cubre las bases, Redis, nginx y la UI, que no tienen agente de APM."
  type        = number
  default     = 300
}

#############################################################################
# Policy
#############################################################################

locals {
  # Todas las apps del ambiente: "<servicio> (<env>)", incluye language-worker.
  app_filter = "appName LIKE '%(${var.environment})'"

  # Hosts del ambiente: el agente de infraestructura de cada VM agrega los
  # atributos custom environment/project a todos sus samples.
  host_filter = "environment = '${var.environment}' AND project = 'snippet-searcher'"

  # Monitores de Synthetics del ambiente (ver synthetics/): "snippet-searcher (<env>) - ping|crud".
  synthetics_filter = "monitorName LIKE 'snippet-searcher (${var.environment}) -%'"
}

resource "newrelic_alert_policy" "service" {
  name                = "snippet-searcher (${var.environment}) - alertas"
  incident_preference = "PER_CONDITION" # un incidente por condición disparada
}

#############################################################################
# Alerta 1 — Exceso de respuestas 5xx (conteo absoluto)
# Cuenta las transacciones web que terminaron en un status 5xx.
#############################################################################

resource "newrelic_nrql_alert_condition" "http_5xx_count" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Exceso de respuestas 5xx"
  type        = "static"
  enabled     = true
  description = "Mas de X respuestas 5xx en 5 min en algun servicio del ambiente. Accion: abrir APM > servicio afectado (el FACET indica cual) > Errors, mirar el stack trace y los logs del contenedor (docker service logs snippet-searcher_<servicio>); correlacionar con el X-Request-ID de nginx; si coincide con un deploy, evaluar rollback."

  nrql {
    query = <<-NRQL
      SELECT count(*) FROM Transaction
      WHERE ${local.app_filter}
        AND (http.statusCode >= 500 OR numeric(httpResponseCode) >= 500)
      FACET appName
    NRQL
  }

  # Se dispara si en 5 minutos hay más de `fivexx_threshold` respuestas 5xx.
  critical {
    operator              = "above"
    threshold             = var.fivexx_threshold
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 2 — Error rate (%) alto
# Proporción de transacciones con error sobre el total. Capta degradación
# aunque el volumen sea distinto al de la alerta de conteo.
#############################################################################

resource "newrelic_nrql_alert_condition" "error_rate" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Error rate alto"
  type        = "static"
  enabled     = true
  description = "Mas de N% de transacciones con error en 5 min. Accion: APM > servicio (ver FACET) > Errors inbox para ver la excepcion dominante; revisar dependencias (DB, Redis, Assets/Azure, Auth0) y logs recientes; si es por un deploy, hacer rollback."

  nrql {
    query = <<-NRQL
      SELECT percentage(count(*), WHERE error IS true) FROM Transaction
      WHERE ${local.app_filter}
      FACET appName
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = var.error_rate_threshold_pct
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 3 — Latencia / degradación de performance
# Un servicio puede devolver 200 pero estar lento. Alerta si el p95 de la
# duración de las transacciones web supera el umbral.
#############################################################################

resource "newrelic_nrql_alert_condition" "latency_p95" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Latencia p95 alta"
  type        = "static"
  enabled     = true
  description = "p95 de latencia web mayor a 2 s durante 5 min. Accion: APM > servicio (ver FACET) > Transactions, ordenar por tiempo y revisar en la traza si el tiempo esta en DB o en llamadas externas; revisar heap/GC en el dashboard (pagina JVM) y escalar o reiniciar el servicio si hay presion de memoria."

  nrql {
    query = <<-NRQL
      SELECT percentile(duration, 95) FROM Transaction
      WHERE ${local.app_filter}
        AND transactionType = 'Web'
      FACET appName
    NRQL
  }

  # p95 por encima de 2 segundos durante 5 minutos.
  critical {
    operator              = "above"
    threshold             = 2
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 4 — Latencia p99 alta (cola de la distribucion)
# El p95 puede verse sano mientras el 1% mas lento de las requests sufre.
#############################################################################

resource "newrelic_nrql_alert_condition" "latency_p99" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Latencia p99 alta"
  type        = "static"
  enabled     = true
  description = "p99 de latencia web mayor a 5 s durante 5 min (peores requests). Accion: APM > servicio (ver FACET) > Transactions > Slowest traces para ubicar la transaccion lenta; revisar timeouts de llamadas externas (Assets/Language/Permissions) y consultas SQL lentas; si afecta al worker o a Redis, revisar la pagina Worker del dashboard."

  nrql {
    query = <<-NRQL
      SELECT percentile(duration, 99) FROM Transaction
      WHERE ${local.app_filter}
        AND transactionType = 'Web'
      FACET appName
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = var.p99_threshold_seconds
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 5 — Redis cerca del limite de memoria (maxmemory = 200 MB)
# Evento custom RedisSaturation (snippet-service, cada 30 s). memoryUsedRatio
# no existe si maxmemory es 0 (ilimitado): en ese caso no hay senal ni alerta.
#############################################################################

resource "newrelic_nrql_alert_condition" "redis_memory" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Redis: memoria alta"
  type        = "static"
  enabled     = true
  description = "Redis usa mas del umbral de su maxmemory (por defecto 80%) durante 5 min. Con politica noeviction Redis rechaza escrituras (las tareas/resultados de los streams dejan de publicarse). Accion: revisar en el dashboard (pagina Saturacion) el largo de los streams tasks/results; si crecen, el worker no consume: revisar language-worker; si es un pico legitimo, subir maxmemory o recortar los streams (XTRIM)."

  nrql {
    query = <<-NRQL
      SELECT max(memoryUsedRatio) FROM RedisSaturation
      WHERE ${local.app_filter}
      FACET appName
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = var.redis_memory_ratio_threshold
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 6 — Cola de tareas sin procesar (tasksPending sostenido)
# Mensajes entregados al grupo language-workers y sin ACK: el worker no da
# abasto o esta caido.
#############################################################################

resource "newrelic_nrql_alert_condition" "tasks_pending" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Redis: tareas pendientes sostenidas"
  type        = "static"
  enabled     = true
  description = "tasksPending (grupo language-workers) por encima del umbral durante 10 min: el worker no procesa al ritmo en que llegan las tareas de lint/format/test. Accion: revisar language-worker (pagina Worker y Redis del dashboard: throughput, errores, logs ERROR); verificar que el contenedor esta vivo (docker service ps snippet-searcher_language-worker); escalar replicas si es carga."

  nrql {
    query = <<-NRQL
      SELECT max(tasksPending) FROM RedisSaturation
      WHERE ${local.app_filter}
      FACET appName
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = var.tasks_pending_threshold
    threshold_duration    = 600
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 7 — CPU del host alta (SystemSample)
#############################################################################

resource "newrelic_nrql_alert_condition" "host_cpu" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Host: CPU alta"
  type        = "static"
  enabled     = true
  description = "CPU de la VM por encima del umbral durante 10 min. Accion: en el dashboard (pagina Saturacion) y con 'docker stats' en la VM identificar el contenedor que consume; si es carga sostenida, escalar la VM o las replicas; si es un loop o fuga, reiniciar el servicio."

  nrql {
    query = <<-NRQL
      SELECT average(cpuPercent) FROM SystemSample
      WHERE ${local.host_filter}
      FACET displayName
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = var.host_cpu_threshold_pct
    threshold_duration    = 600
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 8 — Memoria del host alta (SystemSample)
# No se usa memoryUsedPercent (no es un campo garantizado de SystemSample):
# se calcula usado/total con memoryUsedBytes y memoryTotalBytes.
#############################################################################

resource "newrelic_nrql_alert_condition" "host_memory" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Host: memoria alta"
  type        = "static"
  enabled     = true
  description = "Memoria usada de la VM por encima del umbral durante 10 min (riesgo de OOM-kill de contenedores). Accion: ver memoria por contenedor en el dashboard (pagina Saturacion); reiniciar o limitar el contenedor que crece; considerar una VM mas grande."

  nrql {
    query = <<-NRQL
      SELECT average(memoryUsedBytes) / average(memoryTotalBytes) * 100 FROM SystemSample
      WHERE ${local.host_filter}
      FACET displayName
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = var.host_memory_threshold_pct
    threshold_duration    = 600
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 9 — Disco del host casi lleno (StorageSample)
#############################################################################

resource "newrelic_nrql_alert_condition" "host_disk" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Host: disco alto"
  type        = "static"
  enabled     = true
  description = "Disco de la VM usado por encima del umbral durante 10 min. Accion: en la VM correr 'docker system df' y 'df -h'; limpiar imagenes y volumenes sin uso (docker system prune) y revisar el crecimiento de logs y de los volumenes de Postgres/Azurite."

  nrql {
    query = <<-NRQL
      SELECT max(diskUsedPercent) FROM StorageSample
      WHERE ${local.host_filter}
      FACET displayName, mountPoint
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = var.disk_threshold_pct
    threshold_duration    = 600
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 10 — Synthetics: algun chequeo fallo
# Los monitores (ping cada 5 min, CRUD cada 6 h) generan pocos eventos, asi
# que se usa una ventana grande con cadence y se rellenan con 0 las ventanas
# sin datos; una sola falla en 15 min abre el incidente.
#############################################################################

resource "newrelic_nrql_alert_condition" "synthetics_failures" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Synthetics: chequeo fallido"
  type        = "static"
  enabled     = true
  description = "Un monitor de Synthetics del ambiente fallo (el FACET indica cual: ping = la readiness de snippet-service por nginx no da 200 (sitio caido, TLS, proxy, o snippet-service sin su base o Redis); crud = el flujo crear/leer/borrar snippet con Auth0 fallo). Accion: abrir Synthetics > monitor > resultado fallido (mensaje del assert y request id); si es ping, revisar nginx/VM/certificado y snippet-service con su base y Redis (curl <base_url>/api/actuator/health/readiness); si es crud, revisar Auth0, snippet-service y sus dependencias (Language, Permissions, Assets)."

  nrql {
    query = <<-NRQL
      SELECT count(*) FROM SyntheticCheck
      WHERE ${local.synthetics_filter}
        AND result = 'FAILED'
      FACET monitorName
    NRQL
  }

  critical {
    operator              = "above"
    threshold             = 0
    threshold_duration    = 900
    threshold_occurrences = "at_least_once"
  }

  aggregation_window = 900
  aggregation_method = "cadence"
  fill_option        = "static"
  fill_value         = 0
}

#############################################################################
# Alerta 11 — Servicio caido (healthcheck por perdida de senal)
# El agente Java manda Memory/Heap/Used cada minuto aunque no haya trafico.
# Si una app del ambiente deja de mandarlo, el proceso no esta corriendo (o
# no llega a New Relic). La dispara solo la perdida de senal: el umbral
# critico (count < 0) nunca se cumple.
#############################################################################

resource "newrelic_nrql_alert_condition" "service_down" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Servicio caido (sin senal)"
  type        = "static"
  enabled     = true
  description = "Un servicio del ambiente (el FACET indica cual) dejo de reportar metricas de la JVM: el proceso no esta corriendo o no llega a New Relic. Accion: en la VM correr 'docker stack services snippet-searcher' y 'docker service ps snippet-searcher_<servicio> --no-trunc' para ver si la tarea esta reiniciando (OOM, healthcheck fallido); revisar 'docker service logs snippet-searcher_<servicio>'. Si coincide con un deploy y la senal vuelve sola en unos minutos, es el reinicio esperado."

  nrql {
    query = <<-NRQL
      SELECT count(newrelic.timeslice.value) FROM Metric
      WHERE ${local.app_filter}
        AND metricTimesliceName = 'Memory/Heap/Used'
      FACET appName
    NRQL
  }

  critical {
    operator              = "below"
    threshold             = 0
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  expiration_duration            = var.service_down_after_seconds
  open_violation_on_expiration   = true
  close_violations_on_expiration = false

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Alerta 12 — Contenedor caido (ningun contenedor 'running' de un servicio)
# El agente de infraestructura manda ContainerSample de cada contenedor cada
# ~15 s, con el servicio de Swarm como label. Cuenta solo los 'running': el
# agente sigue reportando los detenidos como 'dead', asi que sin ese filtro la
# senal nunca se corta. Si un servicio se queda sin contenedores corriendo,
# su fila deja de llegar y se abre el incidente por perdida de senal. No
# depende del trafico y cubre lo que no tiene APM: bases, Redis, nginx, UI.
#############################################################################

resource "newrelic_nrql_alert_condition" "container_down" {
  account_id  = var.account_id
  policy_id   = newrelic_alert_policy.service.id
  name        = "Contenedor caido (sin contenedores running)"
  type        = "static"
  enabled     = true
  description = "Un servicio del stack (el FACET indica cual, p. ej. snippet-searcher_assets-db) no tiene ningun contenedor corriendo en la VM. Accion: en la VM 'docker service ps <servicio> --no-trunc' para ver por que se cayo (OOM, healthcheck, error al arrancar) y 'docker service logs <servicio>'; si se escalo a 0 a mano, 'docker service scale <servicio>=N'. Si es una base (assets-db, snippets-db, permissions-db) o Redis, los servicios que dependen de ella van a responder 5xx: revisar sus logs (downstream.failed / downstream.call status=5xx en snippet-service)."

  nrql {
    query = <<-NRQL
      SELECT uniqueCount(containerId) FROM ContainerSample
      WHERE ${local.host_filter}
        AND state = 'running'
        AND label.com.docker.swarm.service.name LIKE 'snippet-searcher_%'
      FACET label.com.docker.swarm.service.name
    NRQL
  }

  critical {
    operator              = "below"
    threshold             = 0
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  expiration_duration            = var.container_down_after_seconds
  open_violation_on_expiration   = true
  close_violations_on_expiration = false

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

#############################################################################
# Notificaciones (opcional) — canal de email conectado a la policy.
# Si no pasás notification_emails, la policy queda sin canal (las alertas
# igual se ven en la UI de New Relic).
#############################################################################

resource "newrelic_notification_destination" "email" {
  count      = length(var.notification_emails) > 0 ? 1 : 0
  account_id = var.account_id
  name       = "snippet-searcher (${var.environment}) - email"
  type       = "EMAIL"

  property {
    key   = "email"
    value = join(",", var.notification_emails)
  }
}

resource "newrelic_notification_channel" "email" {
  count          = length(var.notification_emails) > 0 ? 1 : 0
  account_id     = var.account_id
  name           = "snippet-searcher (${var.environment}) - email channel"
  type           = "EMAIL"
  destination_id = newrelic_notification_destination.email[0].id
  product        = "IINT"

  property {
    key   = "subject"
    value = "Alerta New Relic (${var.environment}): {{issueTitle}}"
  }
}

resource "newrelic_workflow" "email" {
  count                 = length(var.notification_emails) > 0 ? 1 : 0
  account_id            = var.account_id
  name                  = "snippet-searcher (${var.environment}) - workflow"
  muting_rules_handling = "NOTIFY_ALL_ISSUES"

  issues_filter {
    name = "policy-filter"
    type = "FILTER"

    predicate {
      attribute = "labels.policyIds"
      operator  = "EXACTLY_MATCHES"
      values    = [newrelic_alert_policy.service.id]
    }
  }

  destination {
    channel_id = newrelic_notification_channel.email[0].id
  }
}
