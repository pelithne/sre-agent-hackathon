# Part 1: Setup and Deployment

## Overview

In this exercise, you'll deploy the complete workshop infrastructure to Azure, including:
- API Management (Consumption tier)
- Container Apps with a FastAPI application
- PostgreSQL Flexible Server
- Application Insights for monitoring
- Virtual Network with proper segmentation

**Estimated Time:** 60 minutes

## Prerequisites

Before starting, ensure you have:

1. **Azure Subscription** with appropriate permissions to create resources
2. **Azure CLI** installed and configured ([Install guide](https://docs.microsoft.com/en-us/cli/azure/install-azure-cli))
3. **Git** installed
4. **jq** installed for JSON parsing (optional, for testing)

Use **Bash** for the copy/paste command blocks (`bash` starts it from a zsh terminal). The environment and credential helpers can also be sourced in zsh. Install a recent Bicep CLI with `az bicep install` if it is missing; secure outputs require Bicep 0.35.1 or later.

> **Note:** Docker is NOT required. Container images are built using Azure Container Registry build tasks.

## Learning Objectives

By the end of this exercise, you will:
- Deploy cloud infrastructure using Azure Bicep
- Configure API Management with backend services
- Set up Container Apps with managed identity for ACR access
- Test API endpoints through APIM gateway
- Understand the workshop architecture

---

## Step 1: Clone the Repository

```bash
git clone https://github.com/pelithne/sre-agent-hack.git
cd sre-agent-hack
```

---

## Step 2: Login to Azure

```bash
# Login to Azure
az login

# Set your subscription (if you have multiple)
az account set --subscription "<your-subscription-id>"

# Verify your subscription
az account show
```

---

## Step 3: Setup Workshop Environment Helper

Load the workshop environment helper that will automatically persist variables across shell sessions. This can be really helpful in environments like **Azure Cloud Shell** where sessions time out, and you may loose environment variables.

```bash
# Source the workshop environment helper
source scripts/workshop-env.sh

# This will:
# - Load any existing workshop variables from ~/.workshop-env
# - Provide functions for setting persistent variables
# - Ensure variables survive shell timeouts and new sessions
```

If you see "No workshop environment file found", that's normal for first-time setup.

---

## Step 4: Create Resource Group

Choose a unique base name (3-15 characters, lowercase) that will be used for all resources:

```bash
# Set and persist variables using the workshop helper. 
set_var "BASE_NAME" "sre<your-initials>"  # Must be 3-15 characters, lowercase
set_var "LOCATION" "northeurope"          # Or your preferred supported region
set_var "RESOURCE_GROUP" "${BASE_NAME}-workshop"

# Create resource group
az group create \
  --name $RESOURCE_GROUP \
  --location $LOCATION
```


> **Alternative: Traditional Environment Variables**
> 
> If you prefer to work with traditional environment variables instead of the workshop helper:
> ```bash
> export BASE_NAME="srepkpl"
> export LOCATION="northeurope"
> export RESOURCE_GROUP="${BASE_NAME}-workshop"
> ```
> 
> **Note:** With traditional variables, you'll need to manually re-set them if your shell session times out.

> **Note:** The `BASE_NAME` will be used to generate names for all Azure resources (ACR, Container App, APIM, etc.) to ensure they are unique and consistently named. The `set_var` function automatically persists variables to `~/.workshop-env` so they survive shell timeouts och changing from one shell to another.

---

## Step 5: Two-Phase Deployment 

> **Important**: You MUST complete Phase 1 before attempting Phase 2. The phases have dependencies and cannot be skipped.

### Phase 1: Infrastructure Deployment

First, deploy the core infrastructure. This deployment is using infrastructure as code with a bicep template located in ````infra/infrastructure.bicep````

Choose a strong 12-128 character PostgreSQL password and save it in a password manager. Run this prompt as a **single line on its own**, then type the password without surrounding quotes. Reuse this exact value for Phase 2; never save it with `set_var` or paste it into chat.

```bash
printf 'PostgreSQL password: '; IFS= read -r -s POSTGRES_ADMIN_PASSWORD; printf '\nConfirm: '; IFS= read -r -s POSTGRES_PASSWORD_CONFIRM; printf '\n'
```

```bash
[[ ${#POSTGRES_ADMIN_PASSWORD} -ge 12 && ${#POSTGRES_ADMIN_PASSWORD} -le 128 && "$POSTGRES_ADMIN_PASSWORD" == "$POSTGRES_PASSWORD_CONFIRM" ]] || { printf 'Passwords must match and contain 12-128 characters.\n' >&2; false; }
```

Stop and repeat the prompt if validation fails. Do not copy the deployment block until validation succeeds.

```bash
az deployment group create \
  --name infrastructure-deployment-$(date +%Y%m%d-%H%M%S) \
  --resource-group $RESOURCE_GROUP \
  --template-file infra/infrastructure.bicep \
  --parameters baseName=$BASE_NAME \
  --parameters postgresAdminPassword="${POSTGRES_ADMIN_PASSWORD:?Enter and confirm the password first}"
```

**Deployment time: ~10-15 minutes** 

> **What this deploys:**
> - Azure Container Registry (ACR) with managed identity integration
> - Virtual Network with proper segmentation
> - Log Analytics and Application Insights for monitoring
> - PostgreSQL Flexible Server with private networking
> - API Management service
> - Managed Identity with ACR access permissions

#### PostgreSQL regional capacity

The infrastructure template uses the `GeneralPurpose` size `Standard_D2ds_v5` (2 vCores, 8 GiB memory). This costs more than Burstable sizes such as `Standard_B1ms`, but uses a different compute family, which can help when Burstable allocations fail. Capacity is still not guaranteed.

If deployment fails with `RegionalAllocationFailed`, Azure cannot allocate the requested compute size in the selected region. The Bicep compiler warnings are not the cause.

Check which PostgreSQL sizes the region supports:

```bash
az postgres flexible-server list-skus \
  --location "$(az group show --name "$RESOURCE_GROUP" --query location --output tsv)" \
  --output table
```

This lists supported sizes, not guaranteed live capacity. To try another supported pair, add `--parameters postgresSkuName=Standard_B1ms postgresTier=Burstable` to the Phase 1 command, for example. The default pair is `Standard_D2ds_v5` / `GeneralPurpose`. Keep the chosen pair in later deployments to avoid unintended compute changes.

If the region remains capacity-constrained, use a fresh resource group in another region rather than changing the location of the partially deployed stack. PostgreSQL and its delegated virtual network must be in the same region.


### Phase 2: Build Container Image and deploy Container App.

Once infrastructure deployment completes, build your container image:

```bash
# Get ACR name directly from the resource group
ACR_NAME=$(az acr list --resource-group $RESOURCE_GROUP --query "[0].name" -o tsv)

# Save ACR name for later use. Make sure that the echo command outputs the name of the registry
set_var "ACR_NAME" "$ACR_NAME"
echo "ACR Name: $ACR_NAME"

# Build and push the image using ACR build tasks
az acr build \
  --registry $ACR_NAME \
  --image workshop-api:v1.0.0 \
  --file src/api/Dockerfile \
  src/api
```



Now deploy the Container Apps with the built image. This deployment is using the bicep template ````apps.bicep````

```bash
# Get ACR login server
ACR_LOGIN_SERVER=$(az acr show --name $ACR_NAME --query loginServer -o tsv)

# Persist the variable
set_var "ACR_LOGIN_SERVER" "$ACR_LOGIN_SERVER"
echo "ACR Login Server: $ACR_LOGIN_SERVER"


# Deploy Container Apps and APIM
az deployment group create \
  --name apps-deployment-$(date +%Y%m%d-%H%M%S) \
  --resource-group $RESOURCE_GROUP \
  --template-file infra/apps.bicep \
  --parameters baseName=$BASE_NAME \
  --parameters containerImageRegistry=$ACR_LOGIN_SERVER \
  --parameters containerImageName='workshop-api:v1.0.0' \
  --parameters postgresAdminPassword="${POSTGRES_ADMIN_PASSWORD:?Re-enter the original Phase 1 password}"
```

**Deployment time: ~10-15 minutes** (Container Apps + APIM Consumption tier)

Verify the app's direct `/health` and `/health/ready` endpoints before continuing. Readiness must report `"database": "connected"`; deployment success alone does not verify database authentication. Then persist the app group for later exercises:

```bash
set_var "APPS_RESOURCE_GROUP" "$RESOURCE_GROUP"
APP_HOST=$(az containerapp show --resource-group "$APPS_RESOURCE_GROUP" \
  --name "${BASE_NAME}-dev-api" --query properties.configuration.ingress.fqdn --output tsv)
curl --fail-with-body --show-error --connect-timeout 10 --max-time 30 "https://$APP_HOST/health"
curl --fail-with-body --show-error --connect-timeout 10 --max-time 30 "https://$APP_HOST/health/ready"
unset POSTGRES_ADMIN_PASSWORD POSTGRES_PASSWORD_CONFIRM
```

If PostgreSQL is intentionally stopped to save costs, readiness will fail with a connection timeout. Check its state before changing credentials; resume it only when intended, which resumes compute charges.

> **Running from a script:** Variables assigned directly in your terminal must be exported before a separate script can access them. Run `export RESOURCE_GROUP BASE_NAME ACR_LOGIN_SERVER` before starting the script. The `set_var` helper already exports the variables it sets.

#### Retrying Container Apps environment capacity failures

An environment capacity failure can leave the environment in `Failed` state. Later deployments may then report `ManagedEnvironmentNotReadyForAppCreation` instead of retrying environment creation.

To retry with [retry.sh](../retry.sh), stop any existing retry loop with Ctrl+C, then run the following from the repository root using the exact environment name from the failed deployment:

```bash
export RESOURCE_GROUP BASE_NAME ACR_LOGIN_SERVER
./retry.sh "<container-apps-environment-name>"
```

The script first asks permission to clean up the exact named environment, then prompts for the PostgreSQL password used in Phase 1. Before each deployment, it checks the named workshop environment in the selected subscription and resource group. It deletes the environment only if it is still `Failed` and no Container Apps or jobs are attached, including resources in other resource groups. It waits for deletion before redeploying, and stops if safety checks or cleanup fail. Healthy environments and Phase 1 resources are not deleted.

Retries wait 15 minutes after each failed deployment or while an environment is not ready, and stop after the first successful deployment. This cleanup removes the failed-resource blocker, but does not guarantee regional capacity.

#### Regional fallback while retaining Phase 1 resources

You can deploy the network, Container Apps, and dedicated application monitoring into North Europe (`northeurope`), retaining PostgreSQL, ACR and its built image, the managed identity, APIM, and the gateway's monitoring in the original resource group. Do not rerun Phase 1 in the fallback resource group.

When `infrastructureResourceGroupName` differs from the deployment resource group, [apps.bicep](../infra/apps.bicep) creates a regional VNet and dedicated Container Apps subnet with an NSG, peers both VNets, and links the existing PostgreSQL private DNS zone to the new VNet. It also creates a regional Log Analytics workspace and workspace-based Application Insights component for the app. Console/system logs and Python application telemetry use this regional workspace. The shared APIM gateway keeps its original Application Insights logger. The existing PostgreSQL server stays private. The identity must permit cross-region assignment; the workshop identity defaults to isolation scope `None`.

The default fallback network is `10.1.0.0/16` with subnet `10.1.0.0/23`, avoiding the workshop's original `10.0.0.0/16`. Check for conflicts with any other connected networks. If necessary, pass `regionalVnetAddressPrefix` and `regionalContainerAppsSubnetPrefix`, using the same values on every subsequent deployment.

Run these commands in a separate terminal using the same Azure subscription as Phase 1. Load the original workshop variables and retrieve the existing registry hostname without rebuilding the image:

```bash
source scripts/workshop-env.sh
: "${BASE_NAME:?Load the original BASE_NAME before continuing}"
: "${RESOURCE_GROUP:?Load the original RESOURCE_GROUP before continuing}"

ACR_LOGIN_SERVER=$(az acr list --resource-group "$RESOURCE_GROUP" \
  --query "[0].loginServer" --output tsv)
: "${ACR_LOGIN_SERVER:?No existing registry was found in the infrastructure resource group}"
```

Do not continue if these checks fail. Keep `RESOURCE_GROUP` pointing to the original infrastructure. The existing retry script is for the original same-group deployment; do not point it at the fallback resource group.

```bash
FALLBACK_RESOURCE_GROUP="${BASE_NAME}-workshop-neu"
FALLBACK_LOCATION="northeurope"
FALLBACK_DEPLOYMENT="apps-fallback-$(date +%Y%m%d-%H%M%S)"

az group create --name "$FALLBACK_RESOURCE_GROUP" --location "$FALLBACK_LOCATION"

printf 'Phase 1 PostgreSQL password: '; IFS= read -r -s FALLBACK_POSTGRES_PASSWORD; printf '\n'
: "${FALLBACK_POSTGRES_PASSWORD:?Password is required}"

FALLBACK_PARAMETERS=(
  "baseName=$BASE_NAME"
  "infrastructureResourceGroupName=$RESOURCE_GROUP"
  "containerImageRegistry=$ACR_LOGIN_SERVER"
  "containerImageName=workshop-api:v1.0.0"
)

az deployment group what-if \
  --resource-group "$FALLBACK_RESOURCE_GROUP" \
  --template-file infra/apps.bicep \
  --parameters "${FALLBACK_PARAMETERS[@]}" \
  --parameters postgresAdminPassword="$FALLBACK_POSTGRES_PASSWORD" \
  --parameters configureApiManagement=false
```

Review the preview: shared services must not be replaced or removed, and APIM must remain unchanged. The new peering and DNS links in the original resource group are expected. The deploying account needs access to both resource groups, including peering and DNS link permissions.

```bash
az deployment group create \
  --name "$FALLBACK_DEPLOYMENT" \
  --resource-group "$FALLBACK_RESOURCE_GROUP" \
  --template-file infra/apps.bicep \
  --parameters "${FALLBACK_PARAMETERS[@]}" \
  --parameters postgresAdminPassword="$FALLBACK_POSTGRES_PASSWORD" \
  --parameters configureApiManagement=false

FALLBACK_API_URL=$(az deployment group show \
  --resource-group "$FALLBACK_RESOURCE_GROUP" \
  --name "$FALLBACK_DEPLOYMENT" \
  --query properties.outputs.apiContainerAppUrl.value --output tsv)

curl --fail --show-error "$FALLBACK_API_URL/health"
curl --fail --show-error "$FALLBACK_API_URL/health/ready"
```

Require both health checks to succeed before cutover. `/health/ready` verifies the private database connection. Until cutover, `apimApiUrl` is `null` and `deploymentInfo.apim.configurationApplied` is `false`; APIM still has its previous configuration.

**Stop the original Sweden retry loop with Ctrl+C before cutover**, otherwise its eventual success could point the shared APIM backend back to Sweden. Then configure APIM explicitly:

```bash
APIM_NAME=$(az apim list --resource-group "$RESOURCE_GROUP" --query "[0].name" --output tsv)
SHARED_APP_INSIGHTS_NAME=$(az resource list --resource-group "$RESOURCE_GROUP" \
  --resource-type Microsoft.Insights/components --query "[0].name" --output tsv)

az deployment group create \
  --name "apim-cutover-$(date +%Y%m%d-%H%M%S)" \
  --resource-group "$RESOURCE_GROUP" \
  --template-file infra/modules/apim-configuration.bicep \
  --confirm-with-what-if \
  --parameters containerAppUrl="$FALLBACK_API_URL" apimName="$APIM_NAME" \
    appInsightsName="$SHARED_APP_INSIGHTS_NAME" \
    'apiManagementConfig={"apiPathPrefix":"api","apiDisplayName":"Workshop API","apiDescription":"SRE Agent Hackathon Workshop API"}'
```

This APIM-only cutover does not redeploy the app or change its working database secret. After success, persist the application resource group separately so later exercises find its app, alerts, and local monitoring while APIM remains in the infrastructure group:

```bash
set_var "APPS_RESOURCE_GROUP" "$FALLBACK_RESOURCE_GROUP"
unset FALLBACK_POSTGRES_PASSWORD
```

Include both resource groups when configuring the SRE Agent's resource access. The original same-resource-group deployment still configures APIM by default. Regional deployments default to leaving it unchanged. North Europe capacity is not guaranteed. The fallback environment and cross-region peering traffic incur additional charges, and retaining the database and gateway in Sweden does not provide regional disaster recovery.

#### Dedicated monitoring for an existing regional app

For an already-running regional app that still sends telemetry to the shared workspace, use this monitoring-only rollout. It creates the regional Log Analytics workspace and Application Insights component, updates the existing environment's logging destination, and changes only the app's `appinsights-connection-string` secret. **No database password or image rebuild is needed, and APIM is not modified.** The app must restart to load its new Application Insights connection string.

The direct Log Analytics destination is environment-scoped: all apps and jobs in that environment use the selected workspace. Only new telemetry moves; historical data stays in the old workspace. The new resources use the workshop's default 30-day retention and normal ingestion/retention billing.

Deploy monitoring into the existing North Europe application resource group, not the shared infrastructure group:

```bash
REGIONAL_RESOURCE_GROUP="${BASE_NAME}-workshop-neu"
MONITORING_DEPLOYMENT="monitoring-ne-$(date +%Y%m%d-%H%M%S)"

az deployment group create \
  --name "$MONITORING_DEPLOYMENT" \
  --resource-group "$REGIONAL_RESOURCE_GROUP" \
  --template-file infra/monitoring.bicep \
  --parameters baseName="$BASE_NAME" location=northeurope \
  --confirm-with-what-if
```

The preview should create only the regional workspace and Application Insights component. This deployment's outputs contain names and IDs, not keys or connection strings. Secret-bearing outputs in the shared monitoring module are marked secure and are not displayed in deployment history.

After deployment succeeds, retrieve the destination identifiers and configure logging in place. Secret values are captured in local variables without being printed. The targeted secret update preserves the existing database connection secret.

```bash
LOG_ANALYTICS_NAME=$(az deployment group show \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "$MONITORING_DEPLOYMENT" \
  --query properties.outputs.logAnalyticsName.value --output tsv) &&
LOG_ANALYTICS_CUSTOMER_ID=$(az deployment group show \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "$MONITORING_DEPLOYMENT" \
  --query properties.outputs.logAnalyticsCustomerId.value --output tsv) &&
REGIONAL_APP_INSIGHTS_ID=$(az deployment group show \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "$MONITORING_DEPLOYMENT" \
  --query properties.outputs.appInsightsId.value --output tsv) &&
REGIONAL_ENVIRONMENT_ID=$(az containerapp show \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "${BASE_NAME}-dev-api" \
  --query properties.environmentId --output tsv) &&
LOG_ANALYTICS_SHARED_KEY=$(az monitor log-analytics workspace get-shared-keys \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --workspace-name "$LOG_ANALYTICS_NAME" \
  --query primarySharedKey --output tsv) &&
REGIONAL_APP_INSIGHTS_CONNECTION_STRING=$(az resource show \
  --ids "$REGIONAL_APP_INSIGHTS_ID" --api-version 2020-02-02 \
  --query properties.ConnectionString --output tsv) &&
az containerapp env update \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "${REGIONAL_ENVIRONMENT_ID##*/}" \
  --logs-destination log-analytics \
  --logs-workspace-id "$LOG_ANALYTICS_CUSTOMER_ID" \
  --logs-workspace-key="$LOG_ANALYTICS_SHARED_KEY" \
  --output none &&
az containerapp secret set \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "${BASE_NAME}-dev-api" \
  --secrets "appinsights-connection-string=$REGIONAL_APP_INSIGHTS_CONNECTION_STRING" \
  --output none &&
REVISION=$(az containerapp show \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "${BASE_NAME}-dev-api" \
  --query properties.latestReadyRevisionName --output tsv) &&
az containerapp revision restart \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "${BASE_NAME}-dev-api" \
  --revision "$REVISION" &&
unset LOG_ANALYTICS_SHARED_KEY REGIONAL_APP_INSIGHTS_CONNECTION_STRING
```

Stop if any command fails. If the environment update succeeds but the app secret update or restart fails, console/system logs may already be using the new workspace while Python telemetry still uses the old component. Complete the remaining targeted steps before considering the migration finished; do not reset database credentials or recreate the environment.

Verify the environment's customer ID matches the new workspace, then generate fresh traffic:

```bash
az containerapp env show \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "${REGIONAL_ENVIRONMENT_ID##*/}" \
  --query '{location:location,workspaceCustomerId:properties.appLogsConfiguration.logAnalyticsConfiguration.customerId}' \
  --output json

REGIONAL_APP_HOST=$(az containerapp show \
  --resource-group "$REGIONAL_RESOURCE_GROUP" --name "${BASE_NAME}-dev-api" \
  --query properties.configuration.ingress.fqdn --output tsv)

curl --fail-with-body --show-error --retry 12 --retry-delay 5 \
  --retry-max-time 120 --connect-timeout 10 --max-time 20 \
  "https://${REGIONAL_APP_HOST}/health/ready?monitoring-migration=$(date +%Y%m%d%H%M%S)"
```

Require `"database": "connected"` after the restart. Allow several minutes for ingestion, then open **Logs** on the new North Europe workspace and run these queries separately. Verify actual new records, not just the destination setting:

```kql
ContainerAppConsoleLogs_CL
| where TimeGenerated > ago(15m)
| where Log_s contains "monitoring-migration"
| project TimeGenerated, ContainerAppName_s, Log_s
| order by TimeGenerated desc
| take 20
```

```kql
AppTraces
| where TimeGenerated > ago(15m)
| project TimeGenerated, Message
| order by TimeGenerated desc
| take 20
```

The first query verifies environment console logs; the second verifies Python Application Insights telemetry. Table creation can lag initial ingestion. A missing table or no recent rows is not proof of success: wait and verify again before concluding the migration worked.

```bash
set_var "APP_MONITORING_RESOURCE_GROUP" "$REGIONAL_RESOURCE_GROUP"
set_var "APP_LOG_ANALYTICS_WORKSPACE_ID" "$LOG_ANALYTICS_CUSTOMER_ID"
```

Future regional deployments through [apps.bicep](../infra/apps.bicep) use these same monitoring resources automatically. Original same-group deployments continue using Phase 1 monitoring. Keep SRE Agent access to both resource groups: application logs/traces are regional, while shared APIM request telemetry remains in the infrastructure group's workspace.

#### Recovering a PostgreSQL authentication failure

If `/health/ready` reaches PostgreSQL but reports `password authentication failed`, do not cut over APIM. First verify the server and username, use the original Phase 1 password, and restart the app revision after updating its secret. Updating a Container Apps secret alone does not refresh running containers.

If the existing password cannot be recovered, an authorized administrator can reset it to a known value. **This changes the existing server administrator's password. Database contents are retained, but all clients using that administrator account must be updated.** Use a strong password of 12-128 characters and save it in your password manager. Do not paste it into chat or persist it with `set_var`.

Use the same terminal and the fallback variables from the previous section. Set `POSTGRES_SERVER_NAME` to the exact existing server name, not a new server:

```bash
POSTGRES_SERVER_NAME="<existing-postgres-server-name>"
az postgres flexible-server show \
  --resource-group "$RESOURCE_GROUP" \
  --name "$POSTGRES_SERVER_NAME" \
  --query '{server:name,administrator:administratorLogin,state:state}' --output table
```

Verify the target, then run this single line by itself. It prompts twice without echoing the password and works in Bash and zsh:

```bash
printf 'New PostgreSQL administrator password: '; IFS= read -r -s FALLBACK_POSTGRES_PASSWORD; printf '\nConfirm new password: '; IFS= read -r -s CONFIRM_POSTGRES_PASSWORD; printf '\n'
```

Preview the app update first. This does not reset the database or test the new password against it:

```bash
az deployment group what-if \
  --resource-group "$FALLBACK_RESOURCE_GROUP" \
  --template-file infra/apps.bicep \
  --parameters "${FALLBACK_PARAMETERS[@]}" \
  --parameters postgresAdminPassword="$FALLBACK_POSTGRES_PASSWORD" \
  --parameters configureApiManagement=false
```

Proceed only after reviewing the preview. The following block resets the existing database password, synchronizes the app secret, and restarts the running revision. The template URI-encodes credentials so reserved characters in the new password are preserved.

```bash
if [[ ${#FALLBACK_POSTGRES_PASSWORD} -lt 12 || ${#FALLBACK_POSTGRES_PASSWORD} -gt 128 || "$FALLBACK_POSTGRES_PASSWORD" != "$CONFIRM_POSTGRES_PASSWORD" ]]; then
  printf 'Passwords must match and contain 12-128 characters; no reset was attempted.\n' >&2
  false
else
  RESET_DEPLOYMENT="apps-password-sync-$(date +%Y%m%d-%H%M%S)"
  az postgres flexible-server update \
    --resource-group "$RESOURCE_GROUP" \
    --name "$POSTGRES_SERVER_NAME" \
    --admin-password="$FALLBACK_POSTGRES_PASSWORD" \
    --output none &&
  az deployment group create \
    --name "$RESET_DEPLOYMENT" \
    --resource-group "$FALLBACK_RESOURCE_GROUP" \
    --template-file infra/apps.bicep \
    --parameters "${FALLBACK_PARAMETERS[@]}" \
    --parameters postgresAdminPassword="$FALLBACK_POSTGRES_PASSWORD" \
    --parameters configureApiManagement=false &&
  REVISION=$(az containerapp show \
    --name "${BASE_NAME}-dev-api" \
    --resource-group "$FALLBACK_RESOURCE_GROUP" \
    --query properties.latestReadyRevisionName --output tsv) &&
  az containerapp revision restart \
    --name "${BASE_NAME}-dev-api" \
    --resource-group "$FALLBACK_RESOURCE_GROUP" \
    --revision "$REVISION" &&
  unset CONFIRM_POSTGRES_PASSWORD
fi
```

If the database update succeeds but a later command fails, the database already uses the new password. Keep that value and retry only the app deployment/restart steps. Do not revert to the old password.

After restarting, verify database readiness:

```bash
FALLBACK_API_URL=$(az deployment group show \
  --resource-group "$FALLBACK_RESOURCE_GROUP" \
  --name "$RESET_DEPLOYMENT" \
  --query properties.outputs.apiContainerAppUrl.value --output tsv)

curl --fail-with-body --show-error --retry 12 --retry-delay 5 \
  --retry-max-time 120 --connect-timeout 10 --max-time 20 \
  "$FALLBACK_API_URL/health/ready"
```

Only continue to the APIM-only cutover when this returns `"database": "connected"`. Save the new password for all future Phase 1 and Phase 2 deployments; the APIM-only cutover does not need it. Keep it in your password manager, then unset the terminal variable after the app update succeeds.

---

## Step 7: Verify Deployment

Once deployment completes, verify all resources were created successfully:

```bash
# List all resources in the resource group
az resource list \
  --resource-group $RESOURCE_GROUP \
  --output table

if [[ -n "${APPS_RESOURCE_GROUP:-}" && "$APPS_RESOURCE_GROUP" != "$RESOURCE_GROUP" ]]; then
  az resource list --resource-group "$APPS_RESOURCE_GROUP" --output table
fi

```

## Step 8: Get APIM Gateway URL and Subscription Key

```bash
# Get APIM name
APIM_NAME=$(az apim list --resource-group $RESOURCE_GROUP --query "[0].name" -o tsv)

# Get APIM gateway URL
APIM_GATEWAY_URL=$(az apim show \
  --name $APIM_NAME \
  --resource-group $RESOURCE_GROUP \
  --query "gatewayUrl" -o tsv)

# Construct the API URL (APIM gateway + API path)
API_URL="${APIM_GATEWAY_URL}/api"

echo "APIM Gateway URL: $APIM_GATEWAY_URL"
echo "API URL: $API_URL"
set_var "APIM_GATEWAY_URL" "$APIM_GATEWAY_URL"
set_var "API_URL" "$API_URL"

# Get subscription key for APIM
SUBSCRIPTION_KEY=$(az rest \
  --method post \
  --url "https://management.azure.com/subscriptions/$(az account show --query id -o tsv)/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.ApiManagement/service/$APIM_NAME/subscriptions/master/listSecrets?api-version=2021-08-01" \
  --query "primaryKey" -o tsv)

export SUBSCRIPTION_KEY

# Verify all required variables are exported (credentials are never persisted)
echo ""
verify_vars
```

For later sessions, run `source scripts/get-apim-credentials.sh` after loading the workshop configuration. It exports the gateway URL and subscription key without displaying or persisting the key. Do not paste credentials into shell history or enable shell tracing while handling them.

> **Note:** We're testing through APIM which provides API gateway features like rate limiting, authentication, and monitoring. All requests require the `Ocp-Apim-Subscription-Key` header.

---

## Step 9: Test the API Through APIM

### 9.1: Test Health Endpoint

```bash
curl -s -H "Ocp-Apim-Subscription-Key: $SUBSCRIPTION_KEY" "$API_URL/health" | jq .
```

**Expected output:**
```json
{
  "status": "healthy",
  "timestamp": "2025-11-06T12:34:56.789"
}
```

### 9.2: Test Root Endpoint

```bash
curl -s -H "Ocp-Apim-Subscription-Key: $SUBSCRIPTION_KEY" "$API_URL/" | jq .
```

**Expected output:**
```json
{
  "message": "Welcome to Workshop API",
  "version": "1.0.0",
  "endpoints": {
    "health": "/health",
    "items": "/items",
    "docs": "/docs"
  }
}
```

### 9.3: Test CRUD Operations

#### Create an Item
```bash
curl -X POST \
  -H "Content-Type: application/json" \
  -H "Ocp-Apim-Subscription-Key: $SUBSCRIPTION_KEY" \
  -d '{
    "name": "Test Item",
    "description": "My first item",
    "price": 29.99,
    "quantity": 5
  }' \
  "$API_URL/api/items" | jq .
```

**Expected output:**
```json
{
  "name": "Test Item",
  "description": "My first item",
  "price": 29.99,
  "quantity": 5,
  "id": 1,
  "created_at": "2025-11-06T12:34:56.789",
  "updated_at": "2025-11-06T12:34:56.789"
}
```

#### List All Items
```bash
curl -s -H "Ocp-Apim-Subscription-Key: $SUBSCRIPTION_KEY" "$API_URL/api/items" | jq .
```

#### Get Specific Item
```bash
curl -s -H "Ocp-Apim-Subscription-Key: $SUBSCRIPTION_KEY" "$API_URL/api/items/1" | jq .
```

#### Update an Item
```bash
curl -X PUT \
  -H "Content-Type: application/json" \
  -H "Ocp-Apim-Subscription-Key: $SUBSCRIPTION_KEY" \
  -d '{
    "name": "Updated Item",
    "description": "Updated description",
    "price": 39.99,
    "quantity": 10
  }' \
  "$API_URL/api/items/1" | jq .
```

#### Delete an Item
```bash
curl -X DELETE -H "Ocp-Apim-Subscription-Key: $SUBSCRIPTION_KEY" "$API_URL/api/items/1"
```

---

## Step 10: Explore the Azure Portal

1. Navigate to the Azure Portal: https://portal.azure.com
2. Open your resource group: `$RESOURCE_GROUP`
3. Explore the deployed resources:

### Container App
1. In your resource group, find and click on the Container App resource (name: `${BASE_NAME}-dev-api`)
2. **View Metrics**:
   - In the left menu, scroll down to **Monitoring** section
   - Click on **Metrics**
   - Click **+ Add metric**
   - Select metrics like "Requests", "CPU Usage", "Memory Working Set Bytes"
   - Observe request counts and response times
3. **View Log Stream**:
   - In the left menu under **Monitoring**, click **Log stream**
   - Wait a few seconds for logs to appear
   - You should see real-time application logs from your FastAPI service
   - Make an API request (using curl) and watch the logs appear in real-time
4. **Check Revisions**:
   - In the left menu under **Application**, click **Revisions and replicas**
   - You'll see your current revision and deployment history
   - Each deployment creates a new revision for rollback capability

### Application Insights
For a regional deployment, use the Application Insights component in the application resource group for Python traces. The component in the original infrastructure resource group continues to collect shared APIM request telemetry.

1. In your resource group, find and click on the Application Insights resource (name: `${BASE_NAME}-insights`)
2. **Live Metrics**:
   - In the left menu under **Investigate**, click **Live Metrics**
   - Make some API requests using curl
   - Watch real-time telemetry: incoming requests, outgoing requests, overall health
3. **Logs (KQL Queries)**:
   - In the left menu under **Monitoring**, click **Logs**
   - Close the "Queries" dialog if it appears
   - **Important:** Ensure the query mode is set to **KQL** (not Simple mode). Look for a toggle or dropdown at the top of the query editor
   - Try these example queries:
     ```kql
     // View recent API requests
     requests
     | where timestamp > ago(1h)
     | project timestamp, name, url, resultCode, duration
     | order by timestamp desc
     | take 10
     
     // View application traces/logs
     traces
     | where timestamp > ago(1h)
     | project timestamp, message, severityLevel
     | order by timestamp desc
     | take 20
     
     // View dependencies (database calls, external APIs)
     dependencies
     | where timestamp > ago(1h)
     | project timestamp, name, type, target, duration, success
     | order by timestamp desc
     | take 10
     ```
   - Click the **Run** button to execute each query

### PostgreSQL Database
1. In your resource group, find and click on the PostgreSQL Flexible Server (name: `${BASE_NAME}-db`)
2. **Networking Settings**:
   - In the left menu under **Settings**, click **Networking**
   - Verify that public access is disabled (more secure)
   - Check the virtual network integration for private connectivity
3. **Monitoring Metrics**:
   - In the left menu under **Monitoring**, click **Metrics**
   - View database performance metrics like CPU, memory, connections, and storage

---

## Step 11: Verify Integration

### Check Application Insights Integration

This request query checks the shared gateway's Application Insights component. For regional Python traces and console logs, use the dedicated workspace verification queries above.

```bash
# Get Application Insights name
APP_INSIGHTS_NAME=$(az resource list \
  --resource-group $RESOURCE_GROUP \
  --resource-type "microsoft.insights/components" \
  --query "[0].name" -o tsv)


# Persist for use across terminals
set_var "APP_INSIGHTS_NAME" "$APP_INSIGHTS_NAME"

echo "Application Insights App ID: $APP_INSIGHTS_NAME"

# Query Application Insights using CLI
echo ""
echo "Querying Application Insights via CLI..."

# Note: In Azure Cloud Shell, you may need to authenticate with a special scope first:
# az login --scope "https://api.applicationinsights.io/.default"

az monitor app-insights query \
  --apps $APP_INSIGHTS_NAME \
  --resource-group $RESOURCE_GROUP \
  --analytics-query "requests | where timestamp > ago(1h) | project timestamp, name, url, resultCode, duration | order by timestamp desc | take 10" \
  | jq -r '["TIMESTAMP","NAME","URL","RESULT","DURATION"], (.tables[0].rows[] | map(tostring)) | @tsv' \
  | column -t -s $'\t'
```

> **Note:** If you see an error about "Audience https://api.applicationinsights.io is not a supported MSI token audience" in Cloud Shell, this is a known authentication limitation. You can either:
> 1. Run `az login --scope "https://api.applicationinsights.io/.default"` first, or
> 2. Skip this CLI query and use the Azure Portal to view Application Insights data instead

### Check Container App Logs

```bash
az containerapp logs show \
  --name ${BASE_NAME}-dev-api \
  --resource-group "${APPS_RESOURCE_GROUP:-$RESOURCE_GROUP}" \
  --follow
```

Press `Ctrl+C` to stop following logs.

---




## Cleanup (Optional)

> **Important**: Do NOT perform this step if you are planning to move on to Part 2 of the workshop.

If you want to start over or remove all resources:

```bash
# Delete the resource group (removes all resources)
az group delete --name $RESOURCE_GROUP --yes --no-wait

# For a regional fallback, remove its app group only when you intend to delete that app too.
# az group delete --name "$APPS_RESOURCE_GROUP"
```

For a regional fallback, also remove its VNet peering and private DNS link from the shared infrastructure group if that group is being retained. Do not remove shared services still used by another app. Review resource targets before deleting anything.

---

## What's Next?

Now that your infrastructure is deployed and tested, you're ready for:

**[Part 2: SRE Agent Troubleshooting](./part2-troubleshooting.md)** - Learn how to diagnose and fix common issues using Azure SRE Agent.

---

## Quick Reference

### Environment Variables

**Recommended:** Non-secret configuration is saved by the workshop helper. Credentials are shell-local and must be reloaded.
```bash
# All variables persist automatically with:
source scripts/workshop-env.sh
source scripts/get-apim-credentials.sh
```

**Alternative:** If using traditional environment variables, save these for later exercises:
```bash
export BASE_NAME="sre<your-initials>"
export RESOURCE_GROUP="${BASE_NAME}-workshop"
export APIM_URL="<your-apim-gateway-url>"
export SUBSCRIPTION_KEY="<your-subscription-key>"
export ACR_NAME="<your-acr-name>"
```