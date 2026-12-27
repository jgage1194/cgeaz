# Gate test only. Do not merge.
# These resources deliberately violate the Federal Conftest rules:
# Key Vault without purge protection, and SSH/RDP open to the internet.

data "azurerm_client_config" "gate_test" {}

resource "azurerm_key_vault" "gate_test" {
  name                       = "kv-gate-test-cgeaz"
  location                   = azurerm_resource_group.sandbox.location
  resource_group_name        = azurerm_resource_group.sandbox.name
  tenant_id                  = data.azurerm_client_config.gate_test.tenant_id
  sku_name                   = "standard"
  purge_protection_enabled   = false
  soft_delete_retention_days = 7
}

resource "azurerm_network_security_group" "gate_test" {
  name                = "nsg-gate-test-open"
  location            = azurerm_resource_group.sandbox.location
  resource_group_name = azurerm_resource_group.sandbox.name
}

resource "azurerm_network_security_rule" "gate_test_ssh_rdp" {
  name                        = "allow-mgmt-from-internet"
  priority                    = 100
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_ranges     = ["22", "3389"]
  source_address_prefix       = "Internet"
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.sandbox.name
  network_security_group_name = azurerm_network_security_group.gate_test.name
}
