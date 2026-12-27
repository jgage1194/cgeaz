# Gate rule: a Key Vault in this repo must keep purge protection on.
# Matches the Azure Policy cge-audit-kv-purge-protection.
package main

import rego.v1

deny contains msg if {
	some rc in input.resource_changes
	rc.type == "azurerm_key_vault"
	some action in rc.change.actions
	action != "delete"
	rc.change.after.purge_protection_enabled != true
	msg := sprintf("%s: Key Vaults must enable purge protection", [rc.address])
}
