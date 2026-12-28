locals {
  evidence_rg       = data.terraform_remote_state.foundation.outputs.evidence_resource_group_name
  evidence_storage  = data.terraform_remote_state.evidence.outputs.evidence_storage_account
  reports_container = data.terraform_remote_state.evidence.outputs.reports_container
  common_tags = {
    env     = var.environment
    purpose = "grc-narrative"
  }
}

resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

data "azurerm_storage_account" "evidence" {
  name                = local.evidence_storage
  resource_group_name = local.evidence_rg
}

# --- AI Foundry: the model that writes prose. Local auth off; identity or nothing. ---

resource "azurerm_cognitive_account" "foundry" {
  name                  = "aif-grc-digest-${random_string.suffix.result}"
  location              = var.foundry_location
  resource_group_name   = local.evidence_rg
  kind                  = "AIServices"
  sku_name              = "S0"
  custom_subdomain_name = "aif-grc-digest-${random_string.suffix.result}"
  local_auth_enabled    = false
  tags                  = local.common_tags

  identity {
    type = "SystemAssigned"
  }
}

resource "azurerm_cognitive_deployment" "digest" {
  name                 = var.digest_model_name
  cognitive_account_id = azurerm_cognitive_account.foundry.id

  model {
    format  = "OpenAI"
    name    = var.digest_model_name
    version = var.digest_model_version
  }

  sku {
    name     = "GlobalStandard"
    capacity = var.digest_model_capacity
  }
}

# --- Communication Services: delivery only. The digest still exists if mail fails. ---

resource "azurerm_communication_service" "digest" {
  name                = "acs-grc-digest-${random_string.suffix.result}"
  resource_group_name = local.evidence_rg
  data_location       = "United States"
  tags                = local.common_tags
}

resource "azurerm_email_communication_service" "digest" {
  name                = "acs-email-grc-digest-${random_string.suffix.result}"
  resource_group_name = local.evidence_rg
  data_location       = "United States"
  tags                = local.common_tags
}

resource "azurerm_email_communication_service_domain" "digest" {
  name              = "AzureManagedDomain"
  email_service_id  = azurerm_email_communication_service.digest.id
  domain_management = "AzureManaged"
  tags              = local.common_tags
}

resource "azurerm_communication_service_email_domain_association" "digest" {
  communication_service_id = azurerm_communication_service.digest.id
  email_service_domain_id  = azurerm_email_communication_service_domain.digest.id
}

# --- Digest Function: reads WORM reports, writes a prose digest, never decides. ---

resource "azurerm_storage_account" "func_internal" {
  name                            = "stgrcdig${random_string.suffix.result}"
  resource_group_name             = local.evidence_rg
  location                        = var.functions_location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  tags                            = local.common_tags
}

resource "azurerm_service_plan" "digest" {
  name                = "asp-grc-digest-${var.environment}"
  resource_group_name = local.evidence_rg
  location            = var.functions_location
  os_type             = "Linux"
  sku_name            = "Y1"
  tags                = local.common_tags
}

resource "azurerm_linux_function_app" "digest" {
  name                       = "func-grc-digest-${random_string.suffix.result}"
  resource_group_name        = local.evidence_rg
  location                   = var.functions_location
  service_plan_id            = azurerm_service_plan.digest.id
  storage_account_name       = azurerm_storage_account.func_internal.name
  storage_account_access_key = azurerm_storage_account.func_internal.primary_access_key
  https_only                 = true

  identity {
    type = "SystemAssigned"
  }

  site_config {
    minimum_tls_version = "1.2"
    application_stack {
      python_version = "3.11"
    }
  }

  app_settings = {
    "REPORTS_ACCOUNT_URL"            = data.azurerm_storage_account.evidence.primary_blob_endpoint
    "REPORTS_CONTAINER"              = local.reports_container
    "FOUNDRY_ENDPOINT"               = azurerm_cognitive_account.foundry.endpoint
    "FOUNDRY_DEPLOYMENT"             = azurerm_cognitive_deployment.digest.name
    "ACS_ENDPOINT"                   = "https://${azurerm_communication_service.digest.hostname}"
    "ACS_SENDER"                     = "DoNotReply@${azurerm_email_communication_service_domain.digest.from_sender_domain}"
    "DIGEST_EMAIL_TO"                = var.digest_email_to
    "SCM_DO_BUILD_DURING_DEPLOYMENT" = "true"
    "ENABLE_ORYX_BUILD"              = "true"
  }

  tags = local.common_tags

  depends_on = [azurerm_communication_service_email_domain_association.digest]
}

# Narrative identity whitelist: read published reports, write the digest, call the
# model, send mail. No Cosmos, no Defender, no policy remediation.
resource "azurerm_role_assignment" "digest_blob" {
  scope                = data.azurerm_storage_account.evidence.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_linux_function_app.digest.identity[0].principal_id
}

resource "azurerm_role_assignment" "digest_foundry" {
  scope                = azurerm_cognitive_account.foundry.id
  role_definition_name = "Cognitive Services User"
  principal_id         = azurerm_linux_function_app.digest.identity[0].principal_id
}

resource "azurerm_role_assignment" "digest_acs" {
  scope                = azurerm_communication_service.digest.id
  role_definition_name = "Communication and Email Service Owner"
  principal_id         = azurerm_linux_function_app.digest.identity[0].principal_id
}
