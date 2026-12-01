terraform {
  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
    }
  }
}

variable "firewall_policy_id" {
  type = string
}

variable "windows_ip" {
  type = string
}

variable "allow_certificate_validation" {
  type    = bool
  default = false
}

resource "azurerm_firewall_policy_rule_collection_group" "portal" {
  name               = "rcg-windows-azure-portal"
  firewall_policy_id = var.firewall_policy_id
  priority           = 220

  application_rule_collection {
    name     = "allow-windows-azure-portal"
    priority = 220
    action   = "Allow"

    rule {
      name             = "azure-portal-and-sign-in"
      source_addresses = [var.windows_ip]
      destination_fqdns = [
        "portal.azure.com", "*.portal.azure.com", "*.hosting.portal.azure.net",
        "*.hosting-ms.portal.azure.net", "*.reactblade.portal.azure.net",
        "*.ext.azure.com", "management.azure.com", "graph.microsoft.com",
        "*.graph.microsoft.com", "graph.windows.net", "*.graph.windows.net",
        "login.microsoft.com", "login.microsoftonline.com", "login.live.com",
        "*.aadcdn.msftauth.net", "*.aadcdn.msftauthimages.net",
        "*.aadcdn.msauthimages.net", "*.logincdn.msftauth.net",
        "*.msauth.net", "*.aadcdn.microsoftonline-p.com", "*.microsoftonline-p.com",
      ]

      protocols {
        type = "Https"
        port = 443
      }
    }

    dynamic "rule" {
      for_each = var.allow_certificate_validation ? [var.windows_ip] : []
      content {
        name             = "windows-certificate-validation"
        source_addresses = [rule.value]
        destination_fqdns = [
          "crl2.microsoft.com", "caissuers.microsoft.com", "oneocsp.microsoft.com",
          "crl3.digicert.com", "cacerts.digicert.com", "ocsp.digicert.com",
        ]

        protocols {
          type = "Http"
          port = 80
        }
      }
    }
  }
}
