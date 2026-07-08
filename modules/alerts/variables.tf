# Alerts module — an Azure Monitor action group + metric alerts for one Container App.
# Additive and count-gated at the root (var.deploy_alerts), so it is zero-churn where
# alerts aren't enabled.

variable "name_prefix" {
  type        = string
  description = "Resource name prefix (e.g. altop)."
}

variable "resource_group_name" {
  type        = string
  description = "RG to hold the action group + alert rules (the app RG)."
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "app_label" {
  type        = string
  description = "Short app label used in resource names / alert text (e.g. quicksignals)."
}

variable "container_app_id" {
  type        = string
  description = "Resource ID of the Container App the alerts are scoped to."
}

variable "emails" {
  type        = list(string)
  default     = []
  description = "Email addresses that receive the alerts."
}

variable "sms_country_code" {
  type        = string
  default     = ""
  description = "SMS country code (e.g. 1 for US). Empty => no SMS receiver."
}

variable "sms_phone" {
  type        = string
  default     = ""
  description = "SMS phone number, digits only (no +/country code). Empty => no SMS receiver."
}
