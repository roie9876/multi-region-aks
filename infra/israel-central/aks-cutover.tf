variable "deploy_aks1" {
  type        = bool
  default     = false
  description = "Create Israel AKS1 only after West Europe has withdrawn the /17 and the Israel spoke is attached."
}

data "azurerm_virtual_network_peering" "aks1_to_hub" {
  count              = var.deploy_aks1 ? 1 : 0
  name               = "aks1-to-hub"
  virtual_network_id = azurerm_virtual_network.aks1.id
}

data "azurerm_virtual_network_peering" "hub_to_aks1" {
  count              = var.deploy_aks1 ? 1 : 0
  name               = "hub-to-aks1"
  virtual_network_id = azurerm_virtual_network.hub.id
}
