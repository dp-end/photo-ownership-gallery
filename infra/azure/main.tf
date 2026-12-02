data "azurerm_client_config" "current" {}

locals {
  # Storage account names are global, lowercase letters/digits only, max 24 chars.
  # The first 8 characters of the subscription id make ours unique.
  photos_account_name = "pgphotos${substr(replace(data.azurerm_client_config.current.subscription_id, "-", ""), 0, 8)}"
  cosmos_account_name = "cosmos-${var.project}-${substr(replace(data.azurerm_client_config.current.subscription_id, "-", ""), 0, 8)}"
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
