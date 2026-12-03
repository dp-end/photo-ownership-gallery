terraform {
  # Same state bucket as the AWS stack, separate key. Only a person runs
  # this stack; the GitHub role cannot read or write this key.
  backend "s3" {
    bucket       = "photogallery-tfstate-327771416830"
    key          = "bootstrap/terraform.tfstate"
    region       = "eu-north-1"
    use_lockfile = true
    encrypt      = true
  }
}
