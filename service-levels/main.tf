#############################################################################
# Service levels (SLI/SLO) de New Relic como codigo (Terraform)
#############################################################################
# Dos SLOs sobre la API (APM `snippet-service (<env>)`):
#   - Disponibilidad: 99 % de las requests web no terminan en 5xx (7 dias).
#   - Latencia:       95 % de las requests web tardan menos de 1 s (7 dias).
#
# Un state local por modulo: para dev y prod usar un workspace por ambiente
# (si no, aplicar prod y despues dev en la misma carpeta DESTRUYE lo de prod).
#
#   cd service-levels
#   terraform init
#   terraform workspace new prod        # la primera vez (select despues)
#   terraform apply -var 'environment=prod'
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
  description = "Region de la cuenta: US o EU."
  type        = string
  default     = "US"
}

variable "environment" {
  description = "Ambiente (sufijo del appName, NR_ENV): prod o dev."
  type        = string
  default     = "prod"
}

locals {
  app_name = "snippet-service (${var.environment})"

  # Solo transacciones web de esta app.
  valid_where = "appName = '${local.app_name}' AND transactionType = 'Web'"
}

# La entidad APM debe existir (el servicio tiene que haber reportado al menos
# una vez con ese nombre), si no el apply falla en este data source.
data "newrelic_entity" "snippet_service" {
  name   = local.app_name
  domain = "APM"
  type   = "APPLICATION"
}

#############################################################################
# SLO de disponibilidad
#############################################################################
# Atributo de status HTTP: el agente Java actual (>= 8.0) lo reporta como
# `http.statusCode` (entero) en Transaction; los anteriores como `httpResponseCode`
# (string). La expresion cubre ambos; confirmar cual tiene la cuenta.
# Se define por eventos malos (5xx) en vez de "buenos = no 5xx": es
# equivalente (bueno = valido - malo) y no pierde las transacciones sin status.

resource "newrelic_service_level" "availability" {
  guid        = data.newrelic_entity.snippet_service.guid
  name        = "snippet-service (${var.environment}) - disponibilidad"
  description = "Proporcion de requests web que no terminan en 5xx."

  events {
    account_id = var.account_id

    valid_events {
      from  = "Transaction"
      where = local.valid_where
    }

    bad_events {
      from  = "Transaction"
      where = "${local.valid_where} AND (http.statusCode >= 500 OR numeric(httpResponseCode) >= 500)"
    }
  }

  objective {
    target = 99

    time_window {
      rolling {
        count = 7
        unit  = "DAY"
      }
    }
  }
}

#############################################################################
# SLO de latencia
#############################################################################

resource "newrelic_service_level" "latency" {
  guid        = data.newrelic_entity.snippet_service.guid
  name        = "snippet-service (${var.environment}) - latencia"
  description = "Proporcion de requests web que se sirven en menos de 1 s."

  events {
    account_id = var.account_id

    valid_events {
      from  = "Transaction"
      where = local.valid_where
    }

    good_events {
      from  = "Transaction"
      where = "${local.valid_where} AND duration < 1"
    }
  }

  objective {
    target = 95

    time_window {
      rolling {
        count = 7
        unit  = "DAY"
      }
    }
  }
}

output "availability_sli_id" {
  value = newrelic_service_level.availability.sli_id
}

output "latency_sli_id" {
  value = newrelic_service_level.latency.sli_id
}
