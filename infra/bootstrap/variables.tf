variable "github_subject_prefix" {
  type    = string
  default = "repo:dp-end@116250570/photo-ownership-gallery@1481077992"
  # GitHub writes the owner and repo with their permanent numeric ids into the
  # token ("immutable subject"). A new repo with the same name gets other ids,
  # so it can never use these roles. Check with:
  #   gh api repos/<owner>/<repo>/actions/oidc/customization/sub
  description = "Start of the OIDC 'sub' claim of the only repository allowed to sign in"
}

variable "aws_region" {
  type    = string
  default = "eu-north-1"
}

variable "aws_state_bucket" {
  type    = string
  default = "photogallery-tfstate-327771416830"
}

variable "aws_site_bucket" {
  type        = string
  default     = "photo-gallery-site-327771416830"
  description = "Website bucket created by the AWS stack"
}

variable "azure_state_resource_group" {
  type    = string
  default = "rg-photogallery-tfstate"
}

variable "azure_state_storage_account" {
  type    = string
  default = "tfstatepgc7d358b2"
}

variable "azure_app_resource_group" {
  type        = string
  default     = "rg-photo-gallery"
  description = "Resource group created by the Azure stack. GitHub may change things only inside it."
}

variable "gallery_app_client_id" {
  type        = string
  default     = "32dc8e81-eaff-4e62-9e7d-36f0ca5322e2"
  description = "Entra app registration of the gallery (created by the Azure stack)"
}
