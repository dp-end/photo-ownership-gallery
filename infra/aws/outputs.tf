output "site_bucket" {
  description = "S3 bucket that holds the frontend files"
  value       = aws_s3_bucket.site.bucket
}

output "cloudfront_url" {
  description = "Public address of the website"
  value       = "https://${aws_cloudfront_distribution.site.domain_name}"
}

output "cloudfront_distribution_id" {
  description = "Needed later to clear the CloudFront cache after a deploy"
  value       = aws_cloudfront_distribution.site.id
}
