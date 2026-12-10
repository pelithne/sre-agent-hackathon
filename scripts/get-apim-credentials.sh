#!/bin/bash

# Source this helper to export credentials without printing or persisting them.
load_apim_credentials() {
    local apim_name apim_id gateway key
    if [[ -z "${RESOURCE_GROUP:-}" ]]; then
        printf 'RESOURCE_GROUP must name the original infrastructure resource group.\n' >&2
        return 1
    fi
    apim_name=$(az apim list --resource-group "$RESOURCE_GROUP" --query "[0].name" --output tsv) || return 1
    if [[ -z "$apim_name" ]]; then
        printf 'No APIM instance found in %s; refusing to search unrelated groups.\n' "$RESOURCE_GROUP" >&2
        return 1
    fi
    apim_id=$(az apim show --resource-group "$RESOURCE_GROUP" --name "$apim_name" --query id --output tsv) || return 1
    gateway=$(az apim show --resource-group "$RESOURCE_GROUP" --name "$apim_name" --query gatewayUrl --output tsv) || return 1
    if [[ -z "$apim_id" || -z "$gateway" ]]; then
        printf 'APIM did not return its resource ID and gateway URL.\n' >&2
        return 1
    fi
    key=$(az rest --method post \
        --url "https://management.azure.com${apim_id}/subscriptions/master/listSecrets?api-version=2024-05-01" \
        --query primaryKey --output tsv) || return 1
    if [[ -z "$key" ]]; then
        printf 'APIM did not return a subscription key.\n' >&2
        return 1
    fi
    export APIM_NAME="$apim_name" APIM_GATEWAY_URL="$gateway" API_URL="${gateway%/}/api"
    export SUBSCRIPTION_KEY="$key" APIM_URL="$gateway" APIM_KEY="$key"
    printf 'APIM credentials loaded into this shell; key not printed or saved.\n'
}

if [[ -n "${ZSH_VERSION:-}" && "$ZSH_EVAL_CONTEXT" == *:file ]] ||
   [[ -n "${BASH_VERSION:-}" && "${BASH_SOURCE[0]}" != "$0" ]]; then
    load_apim_credentials
else
    printf 'Run: source scripts/get-apim-credentials.sh\n' >&2
    exit 1
fi
