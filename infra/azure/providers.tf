terraform {
  required_version = ">= 1.10"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

# The subscription id is NOT written here. Terraform reads it from the
# ARM_SUBSCRIPTION_ID environment variable (set in the terminal / CI).
provider "azurerm" {
  features {}

  # Do not try to register resource providers on the whole subscription.
  # They were registered once by hand (see README), and the GitHub identity
  # only has rights inside the app resource group, not on the subscription.
  resource_provider_registrations = "none"
}

# Entra ID (sign-in). Uses the same Azure login / tenant.
provider "azuread" {}
