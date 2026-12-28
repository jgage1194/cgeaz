output "digest_function_app" {
  value = azurerm_linux_function_app.digest.name
}

output "digest_principal_id" {
  description = "The narrative identity — filter logs by this to see every digest write."
  value       = azurerm_linux_function_app.digest.identity[0].principal_id
}

output "foundry_endpoint" {
  value = azurerm_cognitive_account.foundry.endpoint
}

output "foundry_deployment" {
  value = azurerm_cognitive_deployment.digest.name
}
