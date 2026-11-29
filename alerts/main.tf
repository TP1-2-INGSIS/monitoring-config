#############################################################################
# Alertas de New Relic como código (Terraform)
#############################################################################
# Define una policy con 3 condiciones de alerta sobre las métricas que el
# agente Java APM ya reporta automáticamente. Una policy por ambiente: las condiciones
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

#############################################################################
# Policy
#############################################################################

locals {
  # Todas las apps del ambiente: "<servicio> (<env>)", incluye language-worker.
  app_filter = "appName LIKE '%(${var.environment})'"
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
        AND httpResponseCode LIKE '5%'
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
