# --- GitHub Actions -> AWS without stored keys (OIDC) -----------------------
# GitHub signs a short-lived token for each workflow run. AWS trusts that
# token only if it comes from our repository, then hands out temporary keys.

locals {
  github_subjects = [
    "${var.github_subject_prefix}:ref:refs/heads/main", # runs on the main branch (deploy)
    "${var.github_subject_prefix}:pull_request",        # runs for pull requests (plan)
  ]
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "github_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.github_subjects
    }
  }
}

resource "aws_iam_role" "github" {
  name                 = "github-actions-photo-gallery"
  assume_role_policy   = data.aws_iam_policy_document.github_trust.json
  max_session_duration = 3600
}

# Only what the AWS stack and the frontend deploy need.
data "aws_iam_policy_document" "github_permissions" {
  # Terraform state of the AWS stack (not the bootstrap state).
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.aws_state_bucket}"]
  }
  statement {
    sid       = "StateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${var.aws_state_bucket}/aws/*"]
  }

  # The website bucket: manage it with Terraform, upload files with s3 sync.
  statement {
    sid     = "SiteBucket"
    actions = ["s3:*"]
    resources = [
      "arn:aws:s3:::${var.aws_site_bucket}",
      "arn:aws:s3:::${var.aws_site_bucket}/*",
    ]
  }

  # CloudFront distribution, origin access control, cache invalidation.
  statement {
    sid       = "CloudFront"
    actions   = ["cloudfront:*"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "github" {
  name   = "photo-gallery-deploy"
  role   = aws_iam_role.github.id
  policy = data.aws_iam_policy_document.github_permissions.json
}
