# Gate rule: App Service and Function apps in this repo must floor TLS at 1.2.
# Matches the Azure Policy cge-audit-app-min-tls.
package main

import rego.v1

app_types := {
	"azurerm_linux_web_app",
	"azurerm_windows_web_app",
	"azurerm_linux_function_app",
	"azurerm_windows_function_app",
}

allowed_tls := {"1.2", "1.3"}

deny contains msg if {
	some rc in input.resource_changes
	rc.type in app_types
	some action in rc.change.actions
	action != "delete"
	some site in object.get(rc.change.after, "site_config", [])
	not site.minimum_tls_version in allowed_tls
	msg := sprintf(
		"%s: minimum TLS must be 1.2 or higher, got %v",
		[rc.address, site.minimum_tls_version],
	)
}

deny contains msg if {
	some rc in input.resource_changes
	rc.type in app_types
	some action in rc.change.actions
	action != "delete"
	count(object.get(rc.change.after, "site_config", [])) == 0
	msg := sprintf("%s: site_config must set minimum TLS 1.2 or higher", [rc.address])
}
