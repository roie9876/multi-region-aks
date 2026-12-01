terraform {
  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
    }
  }
}

variable "regional" {
  type = object({
    name                = string
    location            = string
    resource_group_name = string
    address_prefix      = string
    tags                = map(string)
  })
}

variable "hub" {
  type = object({
    id                  = string
    name                = string
    resource_group_name = string
  })
}

variable "firewall_ip" {
  type = string
}

variable "client_prefixes" {
  type = set(string)
}

resource "azurerm_virtual_network" "monitor" {
  name                = "vnet-${var.regional.name}-monitor"
  resource_group_name = var.regional.resource_group_name
  location            = var.regional.location
  address_space       = [var.regional.address_prefix]
  tags                = var.regional.tags
}

resource "azurerm_subnet" "endpoints" {
  name                              = "private-endpoints"
  resource_group_name               = var.regional.resource_group_name
  virtual_network_name              = azurerm_virtual_network.monitor.name
  address_prefixes                  = [var.regional.address_prefix]
  private_endpoint_network_policies = "RouteTableEnabled"
}

resource "azurerm_virtual_network_peering" "hub_to_monitor" {
  name                      = "peer-hub-to-monitor"
  resource_group_name       = var.hub.resource_group_name
  virtual_network_name      = var.hub.name
  remote_virtual_network_id = azurerm_virtual_network.monitor.id
  allow_forwarded_traffic   = true
}

resource "azurerm_virtual_network_peering" "monitor_to_hub" {
  name                      = "peer-monitor-to-hub"
  resource_group_name       = var.regional.resource_group_name
  virtual_network_name      = azurerm_virtual_network.monitor.name
  remote_virtual_network_id = var.hub.id
  allow_forwarded_traffic   = true

  depends_on = [azurerm_virtual_network_peering.hub_to_monitor]
}

resource "azurerm_route_table" "return" {
  name                = "rt-${var.regional.name}-monitor"
  resource_group_name = var.regional.resource_group_name
  location            = var.regional.location
  tags                = var.regional.tags

  dynamic "route" {
    for_each = var.client_prefixes
    content {
      name                   = "return-${replace(replace(route.value, ".", "-"), "/", "-")}"
      address_prefix         = route.value
      next_hop_type          = "VirtualAppliance"
      next_hop_in_ip_address = var.firewall_ip
    }
  }
}

resource "azurerm_subnet_route_table_association" "return" {
  subnet_id      = azurerm_subnet.endpoints.id
  route_table_id = azurerm_route_table.return.id
}

output "vnet_id" {
  value = azurerm_virtual_network.monitor.id
}

output "endpoint_subnet_id" {
  value      = azurerm_subnet.endpoints.id
  depends_on = [azurerm_virtual_network_peering.monitor_to_hub, azurerm_subnet_route_table_association.return]
}
