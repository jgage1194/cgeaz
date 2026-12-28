variable "environment" {
  type    = string
  default = "dev"
}

variable "functions_location" {
  description = "Region for the digest Function tier. Same free-account quota constraint as stages 03 and 04."
  type        = string
  default     = "westus3"
}

variable "foundry_location" {
  description = "Region for the AI Foundry account. westus3 has gpt-5-mini GlobalStandard quota in this subscription."
  type        = string
  default     = "westus3"
}

variable "digest_model_name" {
  type    = string
  default = "gpt-5-mini"
}

variable "digest_model_version" {
  type    = string
  default = "2025-08-07"
}

variable "digest_model_capacity" {
  description = "GlobalStandard capacity in thousands of TPM. Capacity 1 is too small for a three-report digest."
  type        = number
  default     = 20
}

variable "digest_email_to" {
  description = "Recipient for the weekly digest. Empty skips Communication Services delivery; the WORM artifact still writes."
  type        = string
  default     = ""
}

variable "state_resource_group" {
  type    = string
  default = "rg-grc-tfstate"
}

variable "state_storage_account" {
  type = string
}
