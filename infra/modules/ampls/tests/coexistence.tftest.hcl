mock_provider "azurerm" {}

variables {
  regional = {
    name                    = "aks-migration-lab-il"
    location                = "israelcentral"
    resource_group_name     = "rg-ampls-il-test"
    dns_resource_group_name = "rg-dns-il-test"
    endpoint_subnet_id      = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ampls-il-test/providers/Microsoft.Network/virtualNetworks/hub/subnets/private-endpoints"
    dns_vnet_ids = {
      hub  = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ampls-il-test/providers/Microsoft.Network/virtualNetworks/hub"
      dns  = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ampls-il-test/providers/Microsoft.Network/virtualNetworks/dns"
      aks1 = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ampls-il-test/providers/Microsoft.Network/virtualNetworks/aks1"
    }
    tags = {}
  }
  workspace = {
    id       = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ampls-we-test/providers/Microsoft.OperationalInsights/workspaces/shared"
    location = "westeurope"
  }
}

run "israel_uses_regional_endpoint_and_shared_west_europe_workspace" {
  command = plan

  assert {
    condition = (
      azurerm_private_endpoint.regional.location == "israelcentral" &&
      azurerm_monitor_data_collection_endpoint.configuration.location == "israelcentral" &&
      azurerm_monitor_data_collection_rule.container_logs.location == "westeurope" &&
      azurerm_monitor_private_link_scoped_service.regional["workspace"].linked_resource_id == var.workspace.id &&
      azurerm_monitor_data_collection_rule.container_logs.destinations[0].log_analytics[0].workspace_resource_id == var.workspace.id
    )
    error_message = "The endpoint and configuration DCE must be local while the scope and DCR target the shared West Europe workspace."
  }

  assert {
    condition = (
      length(azurerm_private_dns_zone.regional) == 4 &&
      alltrue([for zone in azurerm_private_dns_zone.regional : zone.resource_group_name == "rg-dns-il-test"]) &&
      azurerm_private_endpoint.regional.resource_group_name == "rg-ampls-il-test" &&
      !contains(keys(azurerm_private_dns_zone.regional), "privatelink.blob.core.windows.net") &&
      toset([for link in azurerm_private_dns_zone_virtual_network_link.regional : link.virtual_network_id]) == toset(values(var.regional.dns_vnet_ids)) &&
      length(azurerm_private_dns_zone_virtual_network_link.regional) == 12
    )
    error_message = "Place only the four Monitor zones in the DNS resource group, keep the endpoint in the Monitor group, and link each regional VNet."
  }
}

run "israel_uses_its_own_workspace_after_cutover" {
  command = plan

  variables {
    workspace = {
      id       = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ampls-il-test/providers/Microsoft.OperationalInsights/workspaces/regional"
      location = "israelcentral"
    }
  }

  assert {
    condition = (
      azurerm_monitor_private_link_scoped_service.regional["workspace"].linked_resource_id == var.workspace.id &&
      azurerm_monitor_data_collection_rule.container_logs.destinations[0].log_analytics[0].workspace_resource_id == var.workspace.id &&
      azurerm_monitor_data_collection_rule.container_logs.location == "israelcentral"
    )
    error_message = "After cutover, both private access and log collection must target the Israel workspace."
  }
}
