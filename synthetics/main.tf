#############################################################################
# Synthetics de New Relic como codigo (Terraform)
#############################################################################
# Dos monitores por ambiente:
#   - snippet-searcher (<env>) - ping : SIMPLE, GET a base_url/api/actuator/health/readiness
#       (nginx + snippet-service listo: su base y Redis; 503 si no lo esta).
#   - snippet-searcher (<env>) - crud : SCRIPT_API, flujo real contra la API
#       (token Auth0 client_credentials -> crear -> leer -> borrar un snippet).
#
# Un state local por modulo: para dev y prod usar un workspace por ambiente
# (si no, aplicar prod y despues dev en la misma carpeta DESTRUYE lo de prod).
#
#   cd synthetics
#   terraform init
#   terraform workspace new prod        # la primera vez (select despues)
#   terraform apply -var 'environment=prod' -var-file=prod.tfvars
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
  description = "Ambiente: prod o dev (va en el nombre de los monitores y de las credenciales)."
  type        = string
  default     = "prod"
}

variable "base_url" {
  description = "URL publica del ambiente, p. ej. https://snippets.example.com (la API cuelga de /api)."
  type        = string
}

variable "auth0_domain" {
  description = "Dominio del tenant de Auth0, sin https:// (p. ej. mi-tenant.us.auth0.com)."
  type        = string
}

variable "auth0_audience" {
  description = "Audience (identifier de la API en Auth0) que valida snippet-service (AUTH0_AUDIENCE)."
  type        = string
}

variable "auth0_client_id" {
  description = "Client id de la aplicacion Machine-to-Machine de Auth0 usada por el monitor."
  type        = string
}

variable "auth0_client_secret" {
  description = "Client secret de la aplicacion Machine-to-Machine de Auth0."
  type        = string
  sensitive   = true
}

variable "locations" {
  description = "Locaciones publicas de Synthetics. El provider no usa el prefijo AWS_ (NerdGraph): SA_EAST_1 = Sao Paulo."
  type        = list(string)
  default     = ["SA_EAST_1"]
}

variable "ping_period" {
  description = "Frecuencia del monitor ping."
  type        = string
  default     = "EVERY_5_MINUTES"
}

variable "crud_period" {
  description = "Frecuencia del monitor CRUD. Los chequeos con script cuentan contra el presupuesto mensual de checks de Synthetics de la cuenta (los ping son mas baratos), por eso el default es espaciado."
  type        = string
  default     = "EVERY_6_HOURS"
}

locals {
  base_url = trimsuffix(var.base_url, "/")
  env_key  = upper(var.environment)

  # Las claves de secure credentials se guardan en mayusculas; se leen en el
  # script como $secure.<CLAVE>.
  client_id_key     = "SNIPPET_SEARCHER_${local.env_key}_AUTH0_CLIENT_ID"
  client_secret_key = "SNIPPET_SEARCHER_${local.env_key}_AUTH0_CLIENT_SECRET"
}

#############################################################################
# Ping
#############################################################################

# Readiness de snippet-service a traves de nginx: cubre DNS, TLS, proxy y que la API pueda
# atender (su base y Redis). Actuator responde 200 solo con status UP (503 si no), asi que
# alcanza con el codigo HTTP. Sin detalles (show-details=never): no expone componentes.
# Requiere imagenes de snippet-service con Actuator: aplicar despues de ese deploy.
resource "newrelic_synthetics_monitor" "ping" {
  status           = "ENABLED"
  name             = "snippet-searcher (${var.environment}) - ping"
  type             = "SIMPLE"
  uri              = "${local.base_url}/api/actuator/health/readiness"
  period           = var.ping_period
  locations_public = var.locations
  verify_ssl       = true

  tag {
    key    = "environment"
    values = [var.environment]
  }
}

#############################################################################
# Credenciales de Auth0 (cifradas; el script las lee con $secure)
#############################################################################

resource "newrelic_synthetics_secure_credential" "auth0_client_id" {
  key         = local.client_id_key
  value       = var.auth0_client_id
  description = "Auth0 M2M client id del monitor CRUD (${var.environment})"
}

resource "newrelic_synthetics_secure_credential" "auth0_client_secret" {
  key         = local.client_secret_key
  value       = var.auth0_client_secret
  description = "Auth0 M2M client secret del monitor CRUD (${var.environment})"
}

#############################################################################
# CRUD (script API)
#############################################################################

resource "newrelic_synthetics_script_monitor" "crud" {
  status           = "ENABLED"
  name             = "snippet-searcher (${var.environment}) - crud"
  type             = "SCRIPT_API"
  period           = var.crud_period
  locations_public = var.locations

  # Runtime vigente segun la doc del provider (el legacy deja de funcionar el 18-nov-2026).
  script_language      = "JAVASCRIPT"
  runtime_type         = "NODE_API"
  runtime_type_version = "22.20.0"

  script = templatefile("${path.module}/crud.js", {
    base_url          = local.base_url
    auth0_domain      = var.auth0_domain
    auth0_audience    = var.auth0_audience
    environment       = var.environment
    client_id_key     = local.client_id_key
    client_secret_key = local.client_secret_key
  })

  tag {
    key    = "environment"
    values = [var.environment]
  }

  depends_on = [
    newrelic_synthetics_secure_credential.auth0_client_id,
    newrelic_synthetics_secure_credential.auth0_client_secret,
  ]
}

output "ping_monitor_id" {
  value = newrelic_synthetics_monitor.ping.id
}

output "crud_monitor_id" {
  value = newrelic_synthetics_script_monitor.crud.id
}
