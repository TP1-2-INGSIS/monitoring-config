#############################################################################
# Dashboard de New Relic como codigo (Terraform)
#############################################################################
# Mismo contenido que dashboards/snippet-searcher.json (para importar por UI).
# Si se cambia uno, cambiar el otro.
#
#   cd dashboards
#   export TF_VAR_account_id=1234567
#   export TF_VAR_api_key=NRAK-xxxx   # User API key, NO la license key
#   terraform init && terraform apply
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

resource "newrelic_one_dashboard" "snippet_searcher" {
  account_id  = var.account_id
  name        = "Snippet Searcher - Observabilidad"
  permissions = "public_read_write"

  page {
    name = "Overview"

    widget_billboard {
      title  = "Throughput (req/min)"
      row    = 1
      column = 1
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT rate(count(*), 1 minute) AS 'req/min' FROM Transaction WHERE appName LIKE '%({{env}})'"
      }
    }

    widget_billboard {
      title  = "Error rate (%)"
      row    = 1
      column = 5
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT percentage(count(*), WHERE error IS true) AS 'error %' FROM Transaction WHERE appName LIKE '%({{env}})'"
      }
    }

    widget_billboard {
      title  = "p95 latency web (s)"
      row    = 1
      column = 9
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT percentile(duration, 95) AS 'p95 (s)' FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})'"
      }
    }

    widget_line {
      title  = "Throughput per service (req/min)"
      row    = 4
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT rate(count(*), 1 minute) FROM Transaction WHERE appName LIKE '%({{env}})' FACET appName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Error rate per service (%)"
      row    = 4
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT percentage(count(*), WHERE error IS true) FROM Transaction WHERE appName LIKE '%({{env}})' FACET appName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "p95 latency per service (s)"
      row    = 7
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT percentile(duration, 95) FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})' FACET appName TIMESERIES AUTO"
      }
    }

    widget_table {
      title  = "Summary per service"
      row    = 7
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) AS 'Requests', percentage(count(*), WHERE error IS true) AS 'Error %', percentile(duration, 95) AS 'p95 (s)', average(duration) AS 'Avg (s)' FROM Transaction WHERE appName LIKE '%({{env}})' FACET appName LIMIT 20"
      }
    }

    widget_table {
      title  = "Top errors"
      row    = 10
      column = 1
      width  = 12
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) FROM TransactionError WHERE appName LIKE '%({{env}})' FACET appName, error.message LIMIT 20"
      }
    }
  }

  page {
    name = "Latency y transacciones lentas"

    widget_table {
      title  = "Slowest transactions (by p95)"
      row    = 1
      column = 1
      width  = 12
      height = 5

      nrql_query {
        account_id = var.account_id
        query      = "SELECT percentile(duration, 95) AS 'p95 (s)', average(duration) AS 'Avg (s)', max(duration) AS 'Max (s)', count(*) AS 'Calls' FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})' FACET appName, name LIMIT 20"
      }
    }

    widget_bar {
      title  = "Avg duration by transaction (s)"
      row    = 6
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(duration) FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})' FACET name LIMIT 10"
      }
    }

    widget_histogram {
      title  = "Web duration distribution"
      row    = 6
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT histogram(duration, 5, 20) FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})'"
      }
    }

    widget_line {
      title  = "Latency percentiles per service (s)"
      row    = 9
      column = 1
      width  = 8
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT percentile(duration, 50, 95, 99) FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})' FACET appName TIMESERIES AUTO"
      }
    }

    widget_pie {
      title  = "HTTP status codes (http.statusCode)"
      row    = 9
      column = 9
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})' FACET http.statusCode"
      }
    }

    widget_pie {
      title  = "HTTP status codes (httpResponseCode, agentes < 8)"
      row    = 12
      column = 9
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) FROM Transaction WHERE transactionType = 'Web' AND appName LIKE '%({{env}})' AND httpResponseCode IS NOT NULL FACET httpResponseCode"
      }
    }
  }

  page {
    name = "JVM"

    widget_line {
      title  = "Heap used (MB)"
      row    = 1
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(newrelic.timeslice.value) FROM Metric WHERE appName LIKE '%({{env}})' AND metricTimesliceName = 'Memory/Heap/Used' FACET appName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Heap committed (MB)"
      row    = 1
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(newrelic.timeslice.value) FROM Metric WHERE appName LIKE '%({{env}})' AND metricTimesliceName = 'Memory/Heap/Committed' FACET appName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "GC time by collector"
      row    = 4
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(newrelic.timeslice.value) FROM Metric WHERE appName LIKE '%({{env}})' AND metricTimesliceName LIKE 'GC/%' FACET appName, metricTimesliceName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "CPU utilization (user)"
      row    = 4
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(newrelic.timeslice.value) FROM Metric WHERE appName LIKE '%({{env}})' AND metricTimesliceName = 'CPU/User/Utilization' FACET appName TIMESERIES AUTO"
      }
    }

    widget_table {
      title  = "Heap used now (MB)"
      row    = 7
      column = 1
      width  = 12
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT latest(newrelic.timeslice.value) FROM Metric WHERE appName LIKE '%({{env}})' AND metricTimesliceName = 'Memory/Heap/Used' FACET appName"
      }
    }
  }

  page {
    name = "Llamadas externas"

    widget_line {
      title  = "Avg external time per request (s)"
      row    = 1
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(externalDuration) FROM Transaction WHERE externalCallCount > 0 AND appName LIKE '%({{env}})' FACET appName TIMESERIES AUTO"
      }
    }

    widget_bar {
      title  = "External calls by service"
      row    = 1
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT sum(externalCallCount) FROM Transaction WHERE appName LIKE '%({{env}})' FACET appName"
      }
    }

    widget_table {
      title  = "Outgoing HTTP calls (spans)"
      row    = 4
      column = 1
      width  = 12
      height = 4

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) AS 'Calls', average(duration.ms) AS 'Avg (ms)' FROM Span WHERE entity.name LIKE '%({{env}})' AND span.kind = 'client' AND category = 'http' FACET entity.name, peer.hostname LIMIT 30"
      }
    }

    widget_line {
      title  = "External time by host (Metric)"
      row    = 8
      column = 1
      width  = 12
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(newrelic.timeslice.value) FROM Metric WHERE appName LIKE '%({{env}})' AND metricTimesliceName LIKE 'External/%/all' FACET appName, metricTimesliceName TIMESERIES AUTO"
      }
    }
  }

  page {
    name = "Worker y Redis"

    widget_markdown {
      title  = "Nota"
      row    = 1
      column = 1
      width  = 12
      height = 2
      text   = "El worker consume streams de Redis en un hilo propio. El agente solo genera Transactions si ese procesamiento esta instrumentado (por ejemplo con @Trace(dispatcher = true)); si los widgets de Transaction salen vacios, usar los de JVM, Logs y Redis de esta pagina."
    }

    widget_line {
      title  = "Worker throughput (tasks/min)"
      row    = 3
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT rate(count(*), 1 minute) FROM Transaction WHERE appName LIKE 'language-worker%' AND appName LIKE '%({{env}})' FACET appName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Worker processing time (s)"
      row    = 3
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(duration), percentile(duration, 95) FROM Transaction WHERE appName LIKE 'language-worker%' AND appName LIKE '%({{env}})' TIMESERIES AUTO"
      }
    }

    widget_table {
      title  = "Worker transactions"
      row    = 6
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) AS 'Count', average(duration) AS 'Avg (s)', percentage(count(*), WHERE error IS true) AS 'Error %' FROM Transaction WHERE appName LIKE 'language-worker%' AND appName LIKE '%({{env}})' FACET name LIMIT 20"
      }
    }

    widget_table {
      title  = "Worker errors"
      row    = 6
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) FROM TransactionError WHERE appName LIKE 'language-worker%' AND appName LIKE '%({{env}})' FACET error.message LIMIT 20"
      }
    }

    widget_line {
      title  = "Worker heap used (MB)"
      row    = 9
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(newrelic.timeslice.value) FROM Metric WHERE appName LIKE 'language-worker%' AND appName LIKE '%({{env}})' AND metricTimesliceName = 'Memory/Heap/Used' FACET appName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Redis operations (Metric)"
      row    = 9
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(newrelic.timeslice.value) FROM Metric WHERE appName LIKE 'language-worker%' AND appName LIKE '%({{env}})' AND metricTimesliceName LIKE 'Datastore/operation/Redis/%' FACET metricTimesliceName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Worker logs by level"
      row    = 12
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT count(*) FROM Log WHERE entity.name LIKE 'language-worker%' AND entity.name LIKE '%({{env}})' FACET level TIMESERIES AUTO"
      }
    }

    widget_table {
      title  = "Worker WARN/ERROR logs"
      row    = 12
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT timestamp, level, message FROM Log WHERE entity.name LIKE 'language-worker%' AND entity.name LIKE '%({{env}})' AND level IN ('WARN', 'ERROR') LIMIT 20"
      }
    }
  }

  page {
    name = "Saturación"

    widget_billboard {
      title  = "Redis memory used (ratio)"
      row    = 1
      column = 1
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT latest(memoryUsedRatio) AS 'used / maxmemory' FROM RedisSaturation WHERE appName LIKE '%({{env}})'"
      }
    }

    widget_line {
      title  = "Redis memory used vs max (MB)"
      row    = 1
      column = 5
      width  = 8
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(usedMemoryBytes) / 1000000 AS 'used MB', average(maxMemoryBytes) / 1000000 AS 'max MB' FROM RedisSaturation WHERE appName LIKE '%({{env}})' TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Redis memory ratio (0..1)"
      row    = 4
      column = 1
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT max(memoryUsedRatio) FROM RedisSaturation WHERE appName LIKE '%({{env}})' TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Redis stream length"
      row    = 4
      column = 7
      width  = 6
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT max(tasksStreamLength) AS 'tasks', max(resultsStreamLength) AS 'results' FROM RedisSaturation WHERE appName LIKE '%({{env}})' TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Redis pending (sin ACK)"
      row    = 7
      column = 1
      width  = 12
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT max(tasksPending) AS 'tasks (language-workers)', max(resultsPending) AS 'results (snippet-service)' FROM RedisSaturation WHERE appName LIKE '%({{env}})' TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Host CPU (%)"
      row    = 10
      column = 1
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(cpuPercent) FROM SystemSample WHERE environment LIKE '{{env}}' FACET displayName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Host memory used (%)"
      row    = 10
      column = 5
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(memoryUsedBytes) / average(memoryTotalBytes) * 100 AS 'memory %' FROM SystemSample WHERE environment LIKE '{{env}}' FACET displayName TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Host disk used (%)"
      row    = 10
      column = 9
      width  = 4
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT max(diskUsedPercent) FROM StorageSample WHERE environment LIKE '{{env}}' FACET displayName, mountPoint TIMESERIES AUTO"
      }
    }

    widget_line {
      title  = "Container memory by container (MB)"
      row    = 13
      column = 1
      width  = 12
      height = 3

      nrql_query {
        account_id = var.account_id
        query      = "SELECT average(memoryUsageBytes) / 1000000 AS 'MB' FROM ContainerSample WHERE environment LIKE '{{env}}' FACET name TIMESERIES AUTO"
      }
    }
  }

  # Filtro de ambiente: reemplaza {{env}} en `appName LIKE '%({{env}})'`.
  variable {
    name                 = "env"
    title                = "Environment"
    type                 = "enum"
    default_values       = ["prod"]
    is_multi_selection   = false
    replacement_strategy = "string"

    item {
      title = "prod"
      value = "prod"
    }

    item {
      title = "dev"
      value = "dev"
    }

    item {
      title = "local"
      value = "local"
    }

    item {
      title = "all"
      value = "%"
    }
  }
}

output "dashboard_url" {
  value = newrelic_one_dashboard.snippet_searcher.permalink
}
