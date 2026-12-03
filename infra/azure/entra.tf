# --- Authentication: Microsoft Entra ID -------------------------------------
# One app registration is used by both sides:
#   * the browser app (SPA) signs the user in and asks for an access token
#   * the API (Function App) accepts only tokens issued for this app

resource "random_uuid" "api_scope" {}

resource "azuread_application" "gallery" {
  display_name = "photo-gallery"
  # Anyone with a Microsoft account may sign in: work/school accounts of any
  # directory and personal accounts (outlook.com, hotmail.com, live.com).
  sign_in_audience = "AzureADandPersonalMicrosoftAccount"

  # Where Entra may send the user back after sign-in.
  single_page_application {
    redirect_uris = [
      "${var.frontend_origin}/",
      "http://localhost:8000/", # local testing of the frontend
    ]
  }

  # The API this app exposes: one permission, "access_as_user".
  api {
    requested_access_token_version = 2

    oauth2_permission_scope {
      id                         = random_uuid.api_scope.result
      value                      = "access_as_user"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Use the photo gallery API"
      admin_consent_description  = "Lets the signed-in user upload and list photos."
      user_consent_display_name  = "Use the photo gallery API"
      user_consent_description   = "Lets the app upload and list your photos."
    }
  }

  # identifier_uris is managed by azuread_application_identifier_uri below;
  # without this, every apply would try to remove the api:// name again.
  # owners is managed by infra/bootstrap (it makes the GitHub identity an
  # owner); without this, the deploy would remove its own ownership.
  lifecycle {
    ignore_changes = [identifier_uris, owners]
  }
}

# api://<client id> - the name the frontend uses when asking for a token.
resource "azuread_application_identifier_uri" "gallery" {
  application_id = azuread_application.gallery.id
  identifier_uri = "api://${azuread_application.gallery.client_id}"
}

# The "enterprise application" that lets users of the directory sign in.
resource "azuread_service_principal" "gallery" {
  client_id = azuread_application.gallery.client_id
}
