variable "location" {
  type        = string
  default     = "northeurope"
  description = "Azure region (westeurope is closed to new customers on this subscription)"
}

variable "cosmos_location" {
  type        = string
  default     = "swedencentral"
  description = "Cosmos DB region. northeurope has no free capacity for new Cosmos accounts on this subscription"
}

variable "project" {
  type    = string
  default = "photo-gallery"
}
