variable "enable_ampls_lab" {
  type        = bool
  default     = true
  description = "Collect West Europe AKS container logs through the regional private endpoint."
}

resource "azurerm_log_analytics_workspace" "ampls" {
  name                           = "log-aks-migration-lab-ampls"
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
  client_prefixes = ["10.42.129.0/24", "10.43.1.0/24", azurerm_subnet.aks2_workloads.address_prefixes[0]]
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
      aks2    = azurerm_virtual_network.aks2.id
      monitor = module.monitor_spoke.vnet_id
    }
    tags = local.tags
  }
  workspace = azurerm_log_analytics_workspace.ampls
}

resource "azurerm_monitor_data_collection_rule_association" "ampls_configuration" {
  for_each                    = var.enable_ampls_lab ? toset(keys(local.aks_clusters)) : toset([])
  target_resource_id          = azurerm_kubernetes_cluster.aks[each.key].id
  data_collection_endpoint_id = module.ampls.configuration_dce_id
}

resource "azurerm_monitor_data_collection_rule_association" "ampls_container_logs" {
  for_each                = var.enable_ampls_lab ? toset(keys(local.aks_clusters)) : toset([])
  name                    = "ampls-container-logs"
  target_resource_id      = azurerm_kubernetes_cluster.aks[each.key].id
  data_collection_rule_id = module.ampls.container_dcr_id
}

resource "azurerm_monitor_diagnostic_setting" "aks" {
  for_each                   = toset(keys(local.aks_clusters))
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
