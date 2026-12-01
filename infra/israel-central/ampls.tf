variable "enable_ampls_lab" {
  type        = bool
  default     = true
  description = "Collect AKS1 container logs privately once the Israel spoke is attached."
}

resource "azurerm_log_analytics_workspace" "ampls" {
  name                           = "log-aks-migration-lab-ampls-il"
  resource_group_name            = data.azurerm_resource_group.spoke["monitor"].name
  location                       = local.location
  sku                            = "PerGB2018"
  retention_in_days              = 30
  internet_ingestion_access_type = "Disabled"
  internet_query_access_type     = "Disabled"
  local_authentication_enabled   = false
  tags                           = local.tags
}

module "monitor_spoke" {
  source = "../modules/monitor-spoke"
  regional = {
    name                = local.name
    location            = local.location
    resource_group_name = data.azurerm_resource_group.spoke["monitor"].name
    address_prefix      = local.monitor_address_prefix
    tags                = local.tags
  }
  hub             = azurerm_virtual_network.hub
  firewall_ip     = azurerm_firewall.hub.ip_configuration[0].private_ip_address
  client_prefixes = var.inspect_aks1_private_traffic ? ["10.42.129.0/24"] : []
}

module "ampls" {
  source = "../modules/ampls"

  regional = {
    dns_resource_group_name = data.azurerm_resource_group.spoke["dns"].name
    name                    = local.name
    location                = local.location
    resource_group_name     = data.azurerm_resource_group.spoke["monitor"].name
    endpoint_subnet_id      = module.monitor_spoke.endpoint_subnet_id
    dns_vnet_ids = {
      hub     = azurerm_virtual_network.hub.id
      dns     = azurerm_virtual_network.dns.id
      aks1    = azurerm_virtual_network.aks1.id
      monitor = module.monitor_spoke.vnet_id
    }
    tags = local.tags
  }
  workspace = azurerm_log_analytics_workspace.ampls
}

resource "azurerm_monitor_data_collection_rule_association" "ampls_configuration" {
  count                       = var.deploy_aks1 && var.enable_ampls_lab && var.inspect_aks1_private_traffic ? 1 : 0
  target_resource_id          = azurerm_kubernetes_cluster.aks["aks1"].id
  data_collection_endpoint_id = module.ampls.configuration_dce_id
}

resource "azurerm_monitor_data_collection_rule_association" "ampls_container_logs" {
  count                   = var.deploy_aks1 && var.enable_ampls_lab && var.inspect_aks1_private_traffic ? 1 : 0
  name                    = "ampls-container-logs"
  target_resource_id      = azurerm_kubernetes_cluster.aks["aks1"].id
  data_collection_rule_id = module.ampls.container_dcr_id
}

resource "azurerm_monitor_diagnostic_setting" "aks" {
  for_each                   = azurerm_kubernetes_cluster.aks
  name                       = "diag-${local.name}-${each.key}"
  target_resource_id         = azurerm_kubernetes_cluster.aks[each.key].id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.ampls.id

  enabled_log {
    category = "kube-apiserver"
  }
}

output "ampls_lab" {
  value = {
    private_endpoint_id = module.ampls.private_endpoint_id
    workspace_id        = azurerm_log_analytics_workspace.ampls.id
  }
}
