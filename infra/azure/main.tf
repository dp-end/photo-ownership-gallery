data "azurerm_client_config" "current" {}

locals {
  # Storage account names are global, lowercase letters/digits only, max 24 chars.
  # The first 8 characters of the subscription id make ours unique.
  photos_account_name = "pgphotos${substr(replace(data.azurerm_client_config.current.subscription_id, "-", ""), 0, 8)}"
  cosmos_account_name = "cosmos-${var.project}-${substr(replace(data.azurerm_client_config.current.subscription_id, "-", ""), 0, 8)}"
  key_vault_name      = "kv-pg-${substr(replace(data.azurerm_client_config.current.subscription_id, "-", ""), 0, 8)}"
}

resource "azurerm_resource_group" "main" {
  name     = "rg-${var.project}"
  location = var.location
}

# --- Private object storage for user photos --------------------------------

resource "azurerm_storage_account" "photos" {
  name                            = local.photos_account_name
  resource_group_name             = azurerm_resource_group.main.name
  location                        = azurerm_resource_group.main.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false # nothing in here can ever be made public
}

resource "azurerm_storage_container" "photos" {
  name                  = "photos"
  storage_account_id    = azurerm_storage_account.photos.id
  container_access_type = "private"
}

resource "azurerm_storage_container" "thumbnails" {
  name                  = "thumbnails"
  storage_account_id    = azurerm_storage_account.photos.id
  container_access_type = "private"
}

# --- Database: Cosmos DB (free tier) ---------------------------------------

resource "azurerm_cosmosdb_account" "main" {
  name                = local.cosmos_account_name
  location            = var.cosmos_location
  resource_group_name = azurerm_resource_group.main.name
  offer_type          = "Standard"
  kind                = "GlobalDocumentDB"
  free_tier_enabled   = true # first 1000 RU/s and 25 GB are free

  # No account keys: apps will sign in with Azure identities instead.
  local_authentication_enabled = false

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = var.cosmos_location
    failover_priority = 0
  }
}

resource "azurerm_cosmosdb_sql_database" "main" {
  name                = "gallery"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.main.name
}

resource "azurerm_cosmosdb_sql_container" "photos" {
  name                = "photos"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.main.name
  database_name       = azurerm_cosmosdb_sql_database.main.name
  partition_key_paths = ["/owner"] # one partition per wallet address
  throughput          = 400        # stays inside the free 1000 RU/s
}

# --- Secrets: Key Vault ----------------------------------------------------
# The API signing key is NOT created by Terraform (it would end up in the
# state file in plain text). The vault is created here; the secret value is
# uploaded once by hand with `az keyvault secret set` (see README).

resource "azurerm_key_vault" "main" {
  name                       = local.key_vault_name
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true # access via Azure roles, no access policies
  soft_delete_retention_days = 7
  purge_protection_enabled   = false # lets `terraform destroy` remove it fully
}

# The project owner may write secrets into the vault.
resource "azurerm_role_assignment" "kv_secrets_admin" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = var.secrets_admin_object_id
}
