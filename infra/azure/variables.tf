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

variable "secrets_admin_object_id" {
  type        = string
  description = "Entra object id of the person allowed to put secrets into Key Vault (set via TF_VAR_secrets_admin_object_id)"
}

variable "project" {
  type    = string
  default = "photo-gallery"
}

variable "frontend_origin" {
  type        = string
  default     = "https://dx1kfbrtdawx0.cloudfront.net"
  description = "CloudFront address of the frontend (output of the AWS stack). Only this site may call the API from a browser."
}

variable "dev_origins" {
  type        = list(string)
  default     = ["http://localhost:8000"]
  description = "Extra browser origins allowed for local testing. Set to [] for a production-only setup."
}

variable "contract_address" {
  type        = string
  default     = "0xCcc5067Cf1abeAeeF71e5Be283c89A539452808d"
  description = "PhotoRegistry contract on Sepolia"
}
