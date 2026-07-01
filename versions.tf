terraform {
  required_version = ">= 1.9, < 2.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.40"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    # Used only by the shared Key Vault path (use_key_vault=true): a propagation
    # wait between the deployer's Secrets Officer grant and the secret writes.
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}
