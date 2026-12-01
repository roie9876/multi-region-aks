terraform {
  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
    }
  }
}

variable "regional" {
  type = object({
    name                    = string
    location                = string
    resource_group_name     = string
    dns_resource_group_name = string
    endpoint_subnet_id      = string
    dns_vnet_ids            = map(string)
    tags                    = map(string)
  })
}

variable "workspace" {
  type = object({
    id       = string
    location = string
  })
}

locals {
  # The fifth AMPLS zone, Blob, is shared by the existing workloads and must not be modified.
  monitor_zones = toset([
    "privatelink.monitor.azure.com",
    "privatelink.oms.opinsights.azure.com",
    "privatelink.ods.opinsights.azure.com",
    "privatelink.agentsvc.azure-automation.net",
  ])
  zone_links = {
    for pair in setproduct(local.monitor_zones, keys(var.regional.dns_vnet_ids)) :
    "${pair[0]}/${pair[1]}" => { zone = pair[0], vnet = pair[1] }
  }
  container_streams = ["Microsoft-ContainerLogV2"]
}

resource "azurerm_monitor_private_link_scope" "regional" {
  name                  = "ampls-${var.regional.name}"
  resource_group_name   = var.regional.resource_group_name
  ingestion_access_mode = "PrivateOnly"
  query_access_mode     = "PrivateOnly"
  tags                  = var.regional.tags
}

resource "azurerm_monitor_data_collection_endpoint" "configuration" {
  name                          = "dce-${var.regional.name}"
  resource_group_name           = var.regional.resource_group_name
  location                      = var.regional.location
  kind                          = "Linux"
  public_network_access_enabled = false
  tags                          = var.regional.tags
}

resource "azurerm_monitor_private_link_scoped_service" "regional" {
  for_each = {
    workspace     = var.workspace.id
    configuration = azurerm_monitor_data_collection_endpoint.configuration.id
  }
  name                = each.key
  resource_group_name = var.regional.resource_group_name
  scope_name          = azurerm_monitor_private_link_scope.regional.name
  linked_resource_id  = each.value
}

resource "azurerm_private_dns_zone" "regional" {
  for_each            = local.monitor_zones
  name                = each.key
  resource_group_name = var.regional.dns_resource_group_name
  tags                = var.regional.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "regional" {
  for_each            = local.zone_links
  name                = "vnl-${var.regional.name}-${each.value.vnet}"
  private_dns_zone_id = azurerm_private_dns_zone.regional[each.value.zone].id
  virtual_network_id  = var.regional.dns_vnet_ids[each.value.vnet]
}

resource "azurerm_private_endpoint" "regional" {
  name                = "pe-${var.regional.name}-monitor"
  resource_group_name = var.regional.resource_group_name
  location            = var.regional.location
  subnet_id           = var.regional.endpoint_subnet_id
  tags                = var.regional.tags

  private_service_connection {
    name                           = "monitor"
    private_connection_resource_id = azurerm_monitor_private_link_scope.regional.id
    subresource_names              = ["azuremonitor"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "monitor"
    private_dns_zone_ids = [for zone in azurerm_private_dns_zone.regional : zone.id]
  }

  depends_on = [azurerm_monitor_private_link_scoped_service.regional]
}

resource "azurerm_monitor_data_collection_rule" "container_logs" {
  name                = "dcr-${var.regional.name}"
  resource_group_name = var.regional.resource_group_name
  location            = var.workspace.location
  kind                = "Linux"
  tags                = var.regional.tags

  destinations {
    log_analytics {
      name                  = "lab-workspace"
      workspace_resource_id = var.workspace.id
    }
  }

  data_flow {
    streams      = local.container_streams
    destinations = ["lab-workspace"]
  }

  data_sources {
    extension {
      name           = "ContainerInsightsExtension"
      extension_name = "ContainerInsights"
      streams        = local.container_streams
      extension_json = jsonencode({
        dataCollectionSettings = {
          enableContainerLogV2 = true
        }
      })
    }
  }
}

output "configuration_dce_id" {
  value = azurerm_monitor_data_collection_endpoint.configuration.id
}

output "container_dcr_id" {
  value = azurerm_monitor_data_collection_rule.container_logs.id
}

output "private_endpoint_id" {
  value = azurerm_private_endpoint.regional.id
}
