terraform {
  backend "s3" {
    bucket       = "photogallery-tfstate-327771416830"
    key          = "aws/terraform.tfstate"
    region       = "eu-north-1"
    use_lockfile = true
    encrypt      = true
  }
}
