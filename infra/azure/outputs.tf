output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "photos_storage_account" {
  value = azurerm_storage_account.photos.name
}

output "cosmos_endpoint" {
  value = azurerm_cosmosdb_account.main.endpoint
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "function_app_name" {
  value = azurerm_function_app_flex_consumption.api.name
}

output "api_base_url" {
  value = "https://${azurerm_function_app_flex_consumption.api.default_hostname}/api"
}
