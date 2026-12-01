variable "enable_ampls_lab" {
  type        = bool
  default     = false
  description = "Deploy the West Europe AMPLS migration lab and collect AKS1 container logs."
}

resource "azurerm_log_analytics_workspace" "ampls" {
  count                          = var.enable_ampls_lab ? 1 : 0
  name                           = "log-aks-migration-lab-ampls"
  resource_group_name            = data.azurerm_resource_group.west_europe.name
  location                       = local.location
  sku                            = "PerGB2018"
  retention_in_days              = 30
  internet_ingestion_access_type = "Disabled"
  internet_query_access_type     = "Disabled"
  local_authentication_enabled   = false
  tags                           = local.tags
}

module "ampls" {
  count  = var.enable_ampls_lab ? 1 : 0
  source = "../modules/ampls"

  regional = {
    name                = local.name
    location            = local.location
    resource_group_name = data.azurerm_resource_group.west_europe.name
    endpoint_subnet_id  = azurerm_subnet.private_endpoints.id
    dns_vnet_ids = {
      hub  = azurerm_virtual_network.hub.id
      dns  = azurerm_virtual_network.dns.id
      aks1 = azurerm_virtual_network.aks1.id
    }
    tags = local.tags
  }
  workspace = azurerm_log_analytics_workspace.ampls[0]
}

resource "azurerm_monitor_data_collection_rule_association" "ampls_configuration" {
  count                       = var.enable_ampls_lab ? 1 : 0
  target_resource_id          = azurerm_kubernetes_cluster.aks["aks1"].id
  data_collection_endpoint_id = module.ampls[0].configuration_dce_id
}

resource "azurerm_monitor_data_collection_rule_association" "ampls_container_logs" {
  count                   = var.enable_ampls_lab ? 1 : 0
  name                    = "ampls-container-logs"
  target_resource_id      = azurerm_kubernetes_cluster.aks["aks1"].id
  data_collection_rule_id = module.ampls[0].container_dcr_id
}

output "ampls_lab" {
  value = var.enable_ampls_lab ? {
    private_endpoint_id = module.ampls[0].private_endpoint_id
    workspace_id        = azurerm_log_analytics_workspace.ampls[0].id
  } : null
}
