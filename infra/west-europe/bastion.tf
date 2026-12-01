variable "bastion_public_ip_name" {
  type        = string
  default     = null
  description = "Set to the existing public IP resource name when adopting a manually created Bastion."
}

resource "azurerm_subnet" "bastion" {
  name                 = "AzureBastionSubnet"
  resource_group_name  = azurerm_virtual_network.aks2.resource_group_name
  virtual_network_name = azurerm_virtual_network.aks2.name
  address_prefixes     = ["10.43.0.0/26"]
}

resource "azurerm_public_ip" "bastion" {
  name                = coalesce(var.bastion_public_ip_name, "pip-${local.name}-bastion")
  resource_group_name = azurerm_virtual_network.aks2.resource_group_name
  location            = local.location
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_bastion_host" "windows" {
  name                = "${azurerm_virtual_network.aks2.name}-bastion"
  resource_group_name = azurerm_virtual_network.aks2.resource_group_name
  location            = local.location
  sku                 = "Basic"
  tags                = local.tags

  ip_configuration {
    name                 = "IpConf"
    subnet_id            = azurerm_subnet.bastion.id
    public_ip_address_id = azurerm_public_ip.bastion.id
  }
}
