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

# Event source for the non-HTTP function: every upload drops a message here,
# and the queue-triggered function turns it into a thumbnail.
resource "azurerm_storage_queue" "thumbnail_jobs" {
  name               = "thumbnail-jobs"
  storage_account_id = azurerm_storage_account.photos.id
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

# --- API: Azure Functions (Flex Consumption, scales to zero) ---------------

# Holds the zipped function code that gets deployed.
resource "azurerm_storage_container" "deploy" {
  name                  = "function-releases"
  storage_account_id    = azurerm_storage_account.photos.id
  container_access_type = "private"
}

# --- Monitoring: logs and traces of the functions ----------------------------

resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${var.project}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 0.5 # hard cap, keeps the bill near zero
}

resource "azurerm_application_insights" "main" {
  name                = "appi-${var.project}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
}

resource "azurerm_service_plan" "func" {
  name                = "asp-${var.project}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption
}

resource "azurerm_function_app_flex_consumption" "api" {
  name                = "func-${var.project}-${substr(replace(data.azurerm_client_config.current.subscription_id, "-", ""), 0, 8)}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  service_plan_id     = azurerm_service_plan.func.id

  storage_container_type      = "blobContainer"
  storage_container_endpoint  = "${azurerm_storage_account.photos.primary_blob_endpoint}${azurerm_storage_container.deploy.name}"
  storage_authentication_type = "SystemAssignedIdentity"

  runtime_name           = "python"
  runtime_version        = "3.12"
  maximum_instance_count = 40
  instance_memory_in_mb  = 2048

  identity {
    type = "SystemAssigned"
  }

  site_config {
    # The connection string only says WHERE to send logs (Microsoft documents
    # it as not secret); it grants no access to read data.
    application_insights_connection_string = azurerm_application_insights.main.connection_string

    cors {
      allowed_origins = concat([var.frontend_origin], var.dev_origins)
    }
  }

  # Addresses only - no keys or passwords. The app signs in with its identity.
  app_settings = {
    # The Flex provider writes a key-based AzureWebJobsStorage connection string
    # on its own. It must stay empty, otherwise it overrides the identity-based
    # setting below (and a storage key would sit in plain app settings).
    AzureWebJobsStorage              = ""
    AzureWebJobsStorage__accountName = azurerm_storage_account.photos.name
    PHOTOS_ACCOUNT_URL               = azurerm_storage_account.photos.primary_blob_endpoint
    QUEUE_ACCOUNT_URL                = azurerm_storage_account.photos.primary_queue_endpoint
    THUMBNAIL_QUEUE                  = azurerm_storage_queue.thumbnail_jobs.name
    # Identity-based connection used by the queue trigger (connection="ThumbnailQueue").
    ThumbnailQueue__queueServiceUri = azurerm_storage_account.photos.primary_queue_endpoint
    COSMOS_ENDPOINT                 = azurerm_cosmosdb_account.main.endpoint
    COSMOS_DATABASE                 = azurerm_cosmosdb_sql_database.main.name
    COSMOS_CONTAINER                = azurerm_cosmosdb_sql_container.photos.name
    KEY_VAULT_URL                   = azurerm_key_vault.main.vault_uri
    SIGNER_SECRET_NAME              = "api-signer-key"
    CONTRACT_ADDRESS                = var.contract_address
    ENTRA_TENANT_ID                 = data.azurerm_client_config.current.tenant_id
    ENTRA_CLIENT_ID                 = azuread_application.gallery.client_id # expected token audience
  }
}

# --- What the function's identity is allowed to do --------------------------

locals {
  func_principal_id = azurerm_function_app_flex_consumption.api.identity[0].principal_id
}

# Read/write photos, thumbnails and its own deployment package.
resource "azurerm_role_assignment" "func_blob" {
  scope                = azurerm_storage_account.photos.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = local.func_principal_id
}

# The Functions runtime keeps trigger bookkeeping in queues and tables.
resource "azurerm_role_assignment" "func_queue" {
  scope                = azurerm_storage_account.photos.id
  role_definition_name = "Storage Queue Data Contributor"
  principal_id         = local.func_principal_id
}

resource "azurerm_role_assignment" "func_table" {
  scope                = azurerm_storage_account.photos.id
  role_definition_name = "Storage Table Data Contributor"
  principal_id         = local.func_principal_id
}

# Read (not write) the signing key.
resource "azurerm_role_assignment" "func_kv" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = local.func_principal_id
}

# Read/write documents in Cosmos DB (built-in "Data Contributor" role).
resource "azurerm_cosmosdb_sql_role_assignment" "func_cosmos" {
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.main.name
  role_definition_id  = "${azurerm_cosmosdb_account.main.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
  principal_id        = local.func_principal_id
  scope               = azurerm_cosmosdb_account.main.id
}
