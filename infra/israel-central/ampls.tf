variable "enable_ampls_lab" {
  type        = bool
  default     = false
  description = "Deploy the Israel Central AMPLS migration lab and collect AKS1 container logs in the selected test workspace."
}

variable "enable_regional_ampls_workspace" {
  type        = bool
  default     = false
  description = "With enable_ampls_lab, create an Israel Central workspace and move Israel AKS1 collection to it."
}

variable "ampls_workspace_resource_group_name" {
  type        = string
  default     = "rg-aks-migration-lab-we"
  description = "Resource group containing the dedicated AMPLS test workspace from the West Europe root."
}

data "azurerm_log_analytics_workspace" "ampls" {
  count               = var.enable_ampls_lab && !var.enable_regional_ampls_workspace ? 1 : 0
  name                = "log-aks-migration-lab-ampls"
  resource_group_name = var.ampls_workspace_resource_group_name
}

resource "azurerm_log_analytics_workspace" "ampls" {
  count                          = var.enable_ampls_lab && var.enable_regional_ampls_workspace ? 1 : 0
  name                           = "log-aks-migration-lab-ampls-il"
  resource_group_name            = data.azurerm_resource_group.israel_central.name
  location                       = local.location
  sku                            = "PerGB2018"
  retention_in_days              = 30
  internet_ingestion_access_type = "Disabled"
  internet_query_access_type     = "Disabled"
  local_authentication_enabled   = false
  tags                           = local.tags
}

locals {
  ampls_workspace = one(concat(
    [for workspace in data.azurerm_log_analytics_workspace.ampls : { id = workspace.id, location = workspace.location }],
    [for workspace in azurerm_log_analytics_workspace.ampls : { id = workspace.id, location = workspace.location }],
  ))
}

module "ampls" {
  count  = var.enable_ampls_lab ? 1 : 0
  source = "../modules/ampls"

  regional = {
    name                = local.name
    location            = local.location
    resource_group_name = data.azurerm_resource_group.israel_central.name
    endpoint_subnet_id  = azurerm_subnet.private_endpoints.id
    dns_vnet_ids = {
      hub  = azurerm_virtual_network.hub.id
      dns  = azurerm_virtual_network.dns.id
      aks1 = azurerm_virtual_network.aks1.id
    }
    tags = local.tags
  }
  workspace = local.ampls_workspace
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
    workspace_id        = local.ampls_workspace.id
  } : null
}
