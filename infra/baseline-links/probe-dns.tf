locals {
  web_probes = {
    aks1   = "10.42.129.6"
    we     = "10.43.2.10"
    il     = "10.42.17.10"
    se     = "10.44.1.5"
    onprem = "10.60.0.12"
    gcp    = "10.70.0.12"
  }
  probe_dns_vnets = {
    we-dns  = { name = "vnet-aks-migration-lab-we-dns", group = "rg-aks-migration-lab-we-dns" }
    we-aks1 = { name = "vnet-aks-migration-lab-we-aks1", group = "rg-aks-migration-lab-we-aks1" }
    we-aks2 = { name = "vnet-aks-migration-lab-we-aks2", group = "rg-aks-migration-lab-we-aks2" }
    il-dns  = { name = "vnet-aks-migration-lab-il-dns", group = "rg-aks-migration-lab-il-dns" }
    il-aks1 = { name = "vnet-aks-migration-lab-il-aks1", group = "rg-aks-migration-lab-il-aks1" }
    il-hub  = { name = "vnet-aks-migration-lab-il-hub", group = "rg-aks-migration-lab-il" }
  }
}

data "azurerm_virtual_network" "probe_dns" {
  for_each            = local.probe_dns_vnets
  name                = each.value.name
  resource_group_name = each.value.group
}

resource "azurerm_private_dns_zone" "web_probes" {
  name                = "azure.lab.internal"
  resource_group_name = local.probe_dns_vnets["we-dns"].group
}

resource "azurerm_private_dns_a_record" "web_probes" {
  for_each            = local.web_probes
  name                = each.key
  private_dns_zone_id = azurerm_private_dns_zone.web_probes.id
  ttl                 = 60
  records             = [each.value]
}

resource "azurerm_private_dns_zone_virtual_network_link" "web_probes" {
  for_each = merge(
    { for name, vnet in data.azurerm_virtual_network.probe_dns : name => vnet.id },
    { se = var.sweden_vnet.id },
  )
  name                = "vnl-probes-${each.key}"
  private_dns_zone_id = azurerm_private_dns_zone.web_probes.id
  virtual_network_id  = each.value
}

data "azurerm_private_dns_zone" "aks_api" {
  for_each = {
    we = "westeurope"
    il = "israelcentral"
  }
  name                = "privatelink.${each.value}.azmk8s.io"
  resource_group_name = local.probe_dns_vnets["${each.key}-dns"].group
}

resource "azurerm_private_dns_zone_virtual_network_link" "aks_api_resolvers" {
  for_each = {
    for pair in setproduct(["we", "il"], ["we", "il"]) :
    "${pair[0]}-${pair[1]}" => { zone = pair[0], resolver = pair[1] }
  }
  name                = "vnl-aks-api-${each.key}"
  private_dns_zone_id = data.azurerm_private_dns_zone.aks_api[each.value.zone].id
  virtual_network_id  = data.azurerm_virtual_network.probe_dns["${each.value.resolver}-dns"].id
}
