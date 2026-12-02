terraform {
  backend "azurerm" {
    resource_group_name  = "rg-photogallery-tfstate"
    storage_account_name = "tfstatepgc7d358b2"
    container_name       = "tfstate"
    key                  = "azure/terraform.tfstate"
    use_azuread_auth     = true
  }
}
