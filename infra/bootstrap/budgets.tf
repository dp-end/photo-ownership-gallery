# --- Budget alerts: $5 per month on each cloud ------------------------------
# E-mail when 80% of the budget is actually spent, and when the month's
# forecast goes over 100%. Kept in bootstrap so CI cannot change them.

variable "budget_email" {
  type    = string
  default = "vuralhabib864@gmail.com"
}

variable "monthly_budget_usd" {
  type    = number
  default = 5
}

# AWS --------------------------------------------------------------------------

resource "aws_budgets_budget" "monthly" {
  name         = "photo-gallery-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }
}

# Azure ------------------------------------------------------------------------

# This budget was first created by hand in the portal; the import block
# brings it under Terraform instead of creating a second one.
import {
  to = azurerm_consumption_budget_subscription.monthly
  id = "/subscriptions/404bb5be-b746-4ac4-b61b-f1a3fe31db92/providers/Microsoft.Consumption/budgets/cloudHomework"
}

resource "azurerm_consumption_budget_subscription" "monthly" {
  name            = "cloudHomework"
  subscription_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
  amount          = var.monthly_budget_usd
  time_grain      = "Monthly"

  time_period {
    start_date = "2026-12-01T00:00:00Z" # must be the first day of a month
  }

  notification {
    enabled        = true
    operator       = "GreaterThan"
    threshold      = 80
    threshold_type = "Actual"
    contact_emails = [var.budget_email]
  }

  notification {
    enabled        = true
    operator       = "GreaterThan"
    threshold      = 100
    threshold_type = "Forecasted"
    contact_emails = [var.budget_email]
  }
}
