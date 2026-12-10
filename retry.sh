#!/bin/bash

(
  trap 'exit 130' INT
  trap 'exit 143' TERM

  : "${RESOURCE_GROUP:?RESOURCE_GROUP must be set and exported}"
  : "${BASE_NAME:?BASE_NAME must be set and exported}"
  : "${ACR_LOGIN_SERVER:?ACR_LOGIN_SERVER must be set and exported}"

  if [[ $# -ne 1 ]]; then
    printf 'Usage: %s <container-apps-environment-name>\n' "$0" >&2
    exit 2
  fi

  environment_name=$1
  if [[ ! "$environment_name" =~ ^[a-z0-9-]+$ || "$environment_name" != "$BASE_NAME"-dev-cae-* ]]; then
    printf 'Environment name must match %s-dev-cae-<unique-suffix>.\n' "$BASE_NAME" >&2
    exit 2
  fi

  subscription_id=$(az account show --query id --output tsv) || exit 1
  : "${subscription_id:?Azure CLI did not return a subscription ID}"
  expected_environment_id="/subscriptions/$subscription_id/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.App/managedEnvironments/$environment_name"

  printf 'Only the named Failed, empty environment may be deleted. Phase 1 resources are retained.\n'
  read -r -p "Allow failed-environment cleanup for $environment_name? [y/N] " cleanup_confirmation
  if [[ "$cleanup_confirmation" != y && "$cleanup_confirmation" != Y ]]; then
    printf 'Cancelled; no resources changed.\n'
    exit 1
  fi

  prepare_environment() {
    local environment_id state resource_type url resources resource_id attached_environment

    environment_id=$(az resource list \
      --subscription "$subscription_id" \
      --resource-group "$RESOURCE_GROUP" \
      --resource-type Microsoft.App/managedEnvironments \
      --query "[?name=='$environment_name'].id" \
      --output tsv) || return 1

    if [[ -z "$environment_id" ]]; then
      return 0
    fi
    if [[ "${environment_id,,}" != "${expected_environment_id,,}" ]]; then
      printf 'Environment lookup did not return exactly the expected resource; stopping.\n' >&2
      return 1
    fi

    state=$(az resource show --subscription "$subscription_id" --ids "$environment_id" \
      --api-version 2024-03-01 --query properties.provisioningState --output tsv) || return 1

    case "$state" in
      Succeeded) return 0 ;;
      Failed) ;;
      ''|None)
        printf 'Could not determine the environment state; refusing cleanup.\n' >&2
        return 1
        ;;
      *)
        printf 'Environment is in state %s; leaving it untouched and waiting.\n' "$state"
        return 2
        ;;
    esac

    for resource_type in containerApps jobs; do
      url="https://management.azure.com/subscriptions/$subscription_id/providers/Microsoft.App/$resource_type?api-version=2024-03-01"
      while [[ -n "$url" ]]; do
        resources=$(az rest --subscription "$subscription_id" --method get --url "$url" \
          --query 'map(&[id, properties.environmentId || properties.managedEnvironmentId], value)' \
          --output tsv) || return 1

        if [[ -n "$resources" ]]; then
          while IFS=$'\t' read -r resource_id attached_environment; do
            if [[ -z "$attached_environment" || "$attached_environment" == None ]]; then
              printf 'Cannot determine the environment for %s; refusing cleanup.\n' "$resource_id" >&2
              return 1
            fi
            if [[ "${attached_environment,,}" == "${environment_id,,}" ]]; then
              printf 'Refusing to delete %s: attached %s resource %s.\n' \
                "$environment_name" "$resource_type" "$resource_id" >&2
              return 1
            fi
          done <<< "$resources"
        fi

        # Fetch pagination separately to avoid requiring another JSON parser.
        url=$(az rest --subscription "$subscription_id" --method get --url "$url" \
          --query "nextLink || ''" --output tsv) || return 1
      done
    done

    state=$(az resource show --subscription "$subscription_id" --ids "$environment_id" \
      --api-version 2024-03-01 --query properties.provisioningState --output tsv) || return 1
    if [[ "$state" != Failed ]]; then
      printf 'Environment state changed to %s; refusing cleanup.\n' "$state" >&2
      return 1
    fi

    printf 'Deleting failed, empty environment %s and waiting for deletion...\n' "$environment_name"
    az resource delete --subscription "$subscription_id" --ids "$environment_id" \
      --api-version 2024-03-01 || return 1
    az resource wait --subscription "$subscription_id" --ids "$environment_id" \
      --api-version 2024-03-01 --deleted --interval 15 --timeout 1800 || return 1
  }

  printf 'Failed-environment cleanup is limited to %s in %s (subscription %s).\n' \
    "$environment_name" "$RESOURCE_GROUP" "$subscription_id"
  read -rsp 'PostgreSQL password: ' POSTGRES_ADMIN_PASSWORD || exit 1
  printf '\n'
  : "${POSTGRES_ADMIN_PASSWORD:?Password cannot be empty}"

  while true; do
    if prepare_environment; then
      if az deployment group create \
        --subscription "$subscription_id" \
        --name "apps-deployment-$(date +%Y%m%d-%H%M%S)" \
        --resource-group "$RESOURCE_GROUP" \
        --template-file infra/apps.bicep \
        --parameters baseName="$BASE_NAME" \
        --parameters containerImageRegistry="$ACR_LOGIN_SERVER" \
        --parameters containerImageName='workshop-api:v1.0.0' \
        --parameters postgresAdminPassword="$POSTGRES_ADMIN_PASSWORD"
      then
        printf 'Deployment succeeded. No further retries.\n'
        break
      fi
    else
      status=$?
      if [[ "$status" -ne 2 ]]; then
        printf 'Environment recovery could not be completed safely; stopping.\n' >&2
        exit "$status"
      fi
    fi

    printf 'Retrying in 15 minutes...\n'
    sleep 900 || exit 1
  done
)