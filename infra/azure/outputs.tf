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

output "entra_tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "entra_client_id" {
  value = azuread_application.gallery.client_id
}

output "api_scope" {
  description = "Scope the frontend asks for when requesting a token"
  value       = "api://${azuread_application.gallery.client_id}/access_as_user"
}
