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
    # Chunk 9 (deploy_entra): creating the Entra External ID (CIAM) tenant is an
    # ARM operation on Microsoft.AzureActiveDirectory/ciamDirectories, which the
    # azurerm provider doesn't model — azapi issues it directly. Only pulled into
    # the plan when deploy_entra=true (the resource is count-gated); the provider
    # block is inert otherwise. NB: the objects INSIDE the external tenant (app
    # registration, user flow, users) are NOT managed here — the azuread provider
    # can't reliably target an external tenant yet (provider issue #1772). Those
    # are created by scripts/entra_setup.sh. See modules/entra_external_id/README.md.
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.0"
    }
  }
}
