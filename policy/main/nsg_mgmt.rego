# Gate rule: this repo must not open SSH or RDP to the internet.
# Matches the Azure Policy cge-audit-nsg-mgmt-ports.
package main

import rego.v1

internet_sources := {"*", "Internet", "0.0.0.0/0", "/0"}

mgmt_ports := {"*", "22", "3389"}

deny contains msg if {
	some rc in input.resource_changes
	rc.type == "azurerm_network_security_rule"
	some action in rc.change.actions
	action != "delete"
	open_mgmt_rule(rc.change.after)
	msg := sprintf(
		"%s: NSG rules must not allow SSH or RDP from the internet",
		[rc.address],
	)
}

deny contains msg if {
	some rc in input.resource_changes
	rc.type == "azurerm_network_security_group"
	some action in rc.change.actions
	action != "delete"
	some rule in rc.change.after.security_rule
	open_mgmt_rule(rule)
	msg := sprintf(
		"%s: NSG rules must not allow SSH or RDP from the internet",
		[rc.address],
	)
}

open_mgmt_rule(rule) if {
	rule.access == "Allow"
	rule.direction == "Inbound"
	internet_source(rule)
	mgmt_port(rule)
}

internet_source(rule) if {
	rule.source_address_prefix in internet_sources
}

internet_source(rule) if {
	some prefix in rule.source_address_prefixes
	prefix in internet_sources
}

mgmt_port(rule) if {
	rule.destination_port_range in mgmt_ports
}

mgmt_port(rule) if {
	some port in rule.destination_port_ranges
	port in mgmt_ports
}
