# --- GitHub Actions -> Azure without stored secrets (workload identity) -----
# An Entra app for GitHub with "federated credentials": Entra accepts
# GitHub's short-lived token for our repo instead of a password.

data "azurerm_client_config" "current" {}

resource "azuread_application" "github" {
  display_name     = "github-actions-photo-gallery"
  sign_in_audience = "AzureADMyOrg"
}

resource "azuread_service_principal" "github" {
  client_id = azuread_application.github.client_id
}

resource "azuread_application_federated_identity_credential" "main" {
  application_id = azuread_application.github.id
  display_name   = "main-branch"
  description    = "Deploy runs on the main branch"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.github_subject_prefix}:ref:refs/heads/main"
}

resource "azuread_application_federated_identity_credential" "pull_request" {
  application_id = azuread_application.github.id
  display_name   = "pull-requests"
  description    = "Plan runs for pull requests"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.github_subject_prefix}:pull_request"
}

# --- Azure resources: only inside the app resource group -------------------

data "azurerm_resource_group" "app" {
  name = var.azure_app_resource_group
}

data "azurerm_storage_account" "state" {
  name                = var.azure_state_storage_account
  resource_group_name = var.azure_state_resource_group
}

# Create, change and delete resources in rg-photo-gallery.
resource "azurerm_role_assignment" "github_contributor" {
  scope                = data.azurerm_resource_group.app.id
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.github.object_id
}

# The Azure stack gives the Function App its roles, so GitHub must be
# allowed to create role assignments - again only inside this group.
resource "azurerm_role_assignment" "github_rbac_admin" {
  scope                = data.azurerm_resource_group.app.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azuread_service_principal.github.object_id
}

# Read/write the Azure stack's Terraform state.
resource "azurerm_role_assignment" "github_state" {
  scope                = data.azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azuread_service_principal.github.object_id
}

# --- Entra ID: manage the gallery app registration -------------------------
# Microsoft Graph permissions for the GitHub app:
#   Application.Read.All        read app registrations (plan)
#   Application.ReadWrite.OwnedBy change only the apps it is an owner of

data "azuread_application_published_app_ids" "well_known" {}

data "azuread_service_principal" "msgraph" {
  client_id = data.azuread_application_published_app_ids.well_known.result["MicrosoftGraph"]
}

resource "azuread_app_role_assignment" "github_graph" {
  for_each = toset(["Application.Read.All", "Application.ReadWrite.OwnedBy"])

  app_role_id         = data.azuread_service_principal.msgraph.app_role_ids[each.value]
  principal_object_id = azuread_service_principal.github.object_id
  resource_object_id  = data.azuread_service_principal.msgraph.object_id
}

data "azuread_application" "gallery" {
  client_id = var.gallery_app_client_id
}

# Makes GitHub an owner of the gallery app (and of nothing else).
resource "azuread_application_owner" "github_owns_gallery" {
  application_id  = data.azuread_application.gallery.id
  owner_object_id = azuread_service_principal.github.object_id
}
