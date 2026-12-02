variable "inspect_aks1_private_traffic" {
  type        = bool
  default     = false
  description = "Enable only while Israel Central is the active owner of the AKS 1 prefix."
}

variable "aks1_firewall_internet_egress" {
  type        = bool
  default     = false
  description = "Route the active Israel AKS 1 cluster's public egress through Azure Firewall."
}

variable "israel_owns_aks1_prefix" {
  type        = bool
  default     = false
  description = "Install Israel hub inspection routes for the migrating /17 only while Israel owns the prefix."
}

variable "inspect_browser_probe" {
  type    = bool
  default = false
}

variable "deny_onprem_browser_probe" {
  type    = bool
  default = false
}

variable "allow_all_lab_firewall_traffic" {
  type        = bool
  default     = false
  description = "Temporarily allow any traffic through the Israel lab firewall for troubleshooting."
}

module "portal_egress" {
  source             = "../modules/portal-egress"
  firewall_policy_id = azurerm_firewall_policy.hub.id
  windows_ip         = local.windows_vm_ip
}

resource "azurerm_route_table" "browser_inspection" {
  for_each = merge({
    workload = {
      subnet_id = azurerm_subnet.workloads.id
      prefixes = concat(
        ["0.0.0.0/0"],
        var.inspect_browser_probe ? [
          "10.60.0.0/24", "10.70.0.0/24",
          "10.43.2.4/32", "10.43.2.10/32",
          "10.44.1.4/32", "10.44.1.5/32"
        ] : [],
        var.inspect_aks1_private_traffic && var.israel_owns_aks1_prefix ? local.aks1_address_space : []
      )
    }
    }, var.inspect_browser_probe ? {
    gateway = {
      subnet_id = azurerm_subnet.gateway.id
      prefixes  = concat(["${local.probe_vm_ip}/32", "${local.windows_vm_ip}/32"], var.inspect_aks1_private_traffic && var.israel_owns_aks1_prefix ? local.aks1_address_space : [])
    }
  } : {})

  name                          = "rt-${local.name}-browser-${each.key}"
  resource_group_name           = data.azurerm_resource_group.israel_central.name
  location                      = local.location
  bgp_route_propagation_enabled = true

  dynamic "route" {
    for_each = each.value.prefixes
    content {
      name                   = "inspect-${replace(replace(route.value, ".", "-"), "/", "-")}"
      address_prefix         = route.value
      next_hop_type          = "VirtualAppliance"
      next_hop_in_ip_address = azurerm_firewall.hub.ip_configuration[0].private_ip_address
    }
  }
}

resource "azurerm_subnet_route_table_association" "browser_inspection" {
  for_each       = var.inspect_browser_probe ? toset(["gateway", "workload"]) : toset(["workload"])
  subnet_id      = each.key == "gateway" ? azurerm_subnet.gateway.id : azurerm_subnet.workloads.id
  route_table_id = azurerm_route_table.browser_inspection[each.key].id

  depends_on = [module.portal_egress]
}

resource "azurerm_route_table" "aks1_inspection" {
  count                         = var.inspect_aks1_private_traffic ? 1 : 0
  name                          = "rt-${local.name}-aks1-inspection"
  resource_group_name           = azurerm_virtual_network.aks1.resource_group_name
  location                      = local.location
  bgp_route_propagation_enabled = true

  dynamic "route" {
    for_each = merge({
      onprem  = "10.60.0.0/24"
      gcp     = "10.70.0.0/24"
      probe   = "${local.probe_vm_ip}/32"
      west    = "10.43.2.10/32"
      sweden  = "10.44.1.5/32"
      dns     = "${local.dns_inbound_ip}/32"
      monitor = local.monitor_address_prefix
    }, var.aks1_firewall_internet_egress ? { internet = "0.0.0.0/0" } : {})
    content {
      name                   = route.key
      address_prefix         = route.value
      next_hop_type          = "VirtualAppliance"
      next_hop_in_ip_address = azurerm_firewall.hub.ip_configuration[0].private_ip_address
    }
  }

  lifecycle {
    precondition {
      condition     = var.inspect_browser_probe
      error_message = "Enable inspect_browser_probe for symmetric GatewaySubnet and probe return routes."
    }
  }
}

resource "azurerm_subnet_route_table_association" "aks1_inspection" {
  count          = var.inspect_aks1_private_traffic ? 1 : 0
  subnet_id      = azurerm_subnet.aks1_nodes.id
  route_table_id = azurerm_route_table.aks1_inspection[0].id
}

resource "azurerm_route_table" "aks1_dns_return" {
  count                         = var.inspect_aks1_private_traffic ? 1 : 0
  name                          = "rt-${local.name}-aks1-dns-return"
  resource_group_name           = azurerm_virtual_network.dns.resource_group_name
  location                      = var.location
  bgp_route_propagation_enabled = true

  route {
    name                   = "aks1"
    address_prefix         = "10.42.129.0/24"
    next_hop_type          = "VirtualAppliance"
    next_hop_in_ip_address = azurerm_firewall.hub.ip_configuration[0].private_ip_address
  }
}

resource "azurerm_subnet_route_table_association" "aks1_dns_return" {
  count          = var.inspect_aks1_private_traffic ? 1 : 0
  subnet_id      = azurerm_subnet.dns_inbound.id
  route_table_id = azurerm_route_table.aks1_dns_return[0].id
}

resource "azurerm_firewall_policy_rule_collection_group" "browser_deny" {
  count              = var.inspect_browser_probe && var.deny_onprem_browser_probe ? 1 : 0
  name               = "rcg-${local.name}-browser-deny"
  firewall_policy_id = azurerm_firewall_policy.hub.id
  priority           = 190

  network_rule_collection {
    name     = "deny-browser-test"
    priority = 190
    action   = "Deny"

    rule {
      name                  = "deny-onprem-client-to-israel-probe"
      protocols             = ["TCP"]
      source_addresses      = ["10.60.0.11"]
      destination_addresses = [local.probe_vm_ip]
      destination_ports     = ["80"]
    }
  }
}
