# These values are identifiers, not secrets. They go into the GitHub
# repository as Actions *variables*.

output "AWS_ROLE_ARN" {
  value = aws_iam_role.github.arn
}

output "AZURE_CLIENT_ID" {
  value = azuread_application.github.client_id
}

output "AZURE_TENANT_ID" {
  value = data.azurerm_client_config.current.tenant_id
}

output "AZURE_SUBSCRIPTION_ID" {
  value = data.azurerm_client_config.current.subscription_id
}
