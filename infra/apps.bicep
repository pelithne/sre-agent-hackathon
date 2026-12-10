// ============================================================================
// Azure SRE Agent Hackathon - Applications Template (Phase 2)
// ============================================================================
// This template deploys applications on top of existing infrastructure:
// - Container Apps Environment with VNET integration
// - Container Apps with the actual built images
// - APIM integration
// ============================================================================

targetScope = 'resourceGroup'

import { ResourceTags } from './modules/types.bicep'

// ============================================================================
// Parameters
// ============================================================================

@description('The primary location for all resources')
param location string = resourceGroup().location

@description('Resource group containing the existing Phase 1 infrastructure')
@minLength(1)
param infrastructureResourceGroupName string = resourceGroup().name

@description('Configure the shared APIM backend. Defaults to false when deploying into a different resource group.')
param configureApiManagement bool = toLower(infrastructureResourceGroupName) == toLower(resourceGroup().name)

@description('Address space for the new regional VNet. Must not overlap the existing infrastructure VNet.')
param regionalVnetAddressPrefix string = '10.1.0.0/16'

@description('Dedicated Container Apps subnet inside the new regional VNet')
param regionalContainerAppsSubnetPrefix string = '10.1.0.0/23'

@description('Environment name (e.g., dev, staging, prod)')
@minLength(2)
@maxLength(10)
param environmentName string = 'dev'

@description('Base name for resources (used to generate unique resource names)')
@minLength(3)
@maxLength(15)
param baseName string = 'sreagent'

@description('Container image registry URL')
param containerImageRegistry string

@description('Container image name and tag')
param containerImageName string = 'workshop-api:v1.0.0'

@description('PostgreSQL administrator username')
param postgresAdminUsername string = 'sqladmin'

@description('PostgreSQL administrator password')
@secure()
param postgresAdminPassword string

@description('Tags to apply to all resources')
param tags ResourceTags = {
  Environment: environmentName
  ManagedBy: 'Bicep'
  Project: 'SRE-Agent-Hackathon'
}

// ============================================================================
// Variables
// ============================================================================

var uniqueSuffix = uniqueString(resourceGroup().id)
var namingPrefix = '${baseName}-${environmentName}'
var isRegionalDeployment = toLower(infrastructureResourceGroupName) != toLower(resourceGroup().name)
var infrastructureUniqueSuffix = isRegionalDeployment ? uniqueString(infrastructureResourceGroup.id) : uniqueSuffix
var configuredApimApiUrl = configureApiManagement ? apimConfiguration!.outputs.apiUrl : null

// Configuration objects for modules
var namingConfig = {
  baseName: baseName
  environmentName: environmentName
  uniqueSuffix: uniqueSuffix
  namingPrefix: namingPrefix
}

var containerAppConfig = {
  image: '${containerImageRegistry}/${containerImageName}'
  cpu: '0.5'
  memory: '1.0Gi'
  minReplicas: 1
  maxReplicas: 5
  targetPort: 8080
  environmentVariables: [
    {
      name: 'DATABASE_URL'
      secretRef: 'db-connection-string'
    }
    {
      name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
      secretRef: 'appinsights-connection-string'
    }
  ]
}

var databaseConfig = {
  adminUsername: postgresAdminUsername
  adminPassword: postgresAdminPassword
  databaseName: 'workshopdb'
}

var apiManagementConfig = {
  skuName: 'Consumption'
  skuCapacity: 0
  publisherEmail: 'admin@workshop.local'
  publisherName: 'Workshop Admin'
  apiPathPrefix: 'api'
  apiDisplayName: 'Workshop API'
  apiDescription: 'SRE Agent Hackathon Workshop API'
}

// ============================================================================
// Existing Resource References
// ============================================================================

// Reference existing resources from Phase 1
resource infrastructureResourceGroup 'Microsoft.Resources/resourceGroups@2024-03-01' existing = {
  name: infrastructureResourceGroupName
  scope: subscription()
}

resource existingVnet 'Microsoft.Network/virtualNetworks@2023-04-01' existing = {
  name: '${namingPrefix}-vnet'
  scope: resourceGroup(infrastructureResourceGroupName)
}

resource existingLogAnalytics 'Microsoft.OperationalInsights/workspaces@2022-10-01' existing = {
  name: '${namingPrefix}-logs-${uniqueSuffix}'
}

resource existingAppInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: '${namingPrefix}-ai-${uniqueSuffix}'
}

resource existingManagedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: '${namingPrefix}-identity'
  scope: resourceGroup(infrastructureResourceGroupName)
}

resource existingACR 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: '${baseName}${environmentName}acr${infrastructureUniqueSuffix}'
  scope: resourceGroup(infrastructureResourceGroupName)
}

resource existingApim 'Microsoft.ApiManagement/service@2023-09-01-preview' existing = {
  name: '${namingPrefix}-apim-${infrastructureUniqueSuffix}'
  scope: resourceGroup(infrastructureResourceGroupName)
}

resource existingPostgresServer 'Microsoft.DBforPostgreSQL/flexibleServers@2022-12-01' existing = {
  name: '${namingPrefix}-psql-${infrastructureUniqueSuffix}'
  scope: resourceGroup(infrastructureResourceGroupName)
}

// Get subnet references
var containerAppsSubnetId = isRegionalDeployment
  ? regionalNetworking!.outputs.containerAppsSubnetId
  : '${existingVnet.id}/subnets/container-apps-subnet'

// ============================================================================
// Module Deployments
// ============================================================================

module regionalNetworking './modules/regional-networking.bicep' = if (isRegionalDeployment) {
  name: 'regional-networking-deployment'
  params: {
    location: location
    namingConfig: namingConfig
    tags: tags
    vnetAddressPrefix: regionalVnetAddressPrefix
    containerAppsSubnetPrefix: regionalContainerAppsSubnetPrefix
    infrastructureResourceGroupName: infrastructureResourceGroupName
    infrastructureVnetName: existingVnet.name
    postgresDnsZoneName: '${baseName}.postgres.database.azure.com'
  }
}

module regionalMonitoring './modules/monitoring.bicep' = if (isRegionalDeployment) {
  name: 'monitoring-deployment'
  params: {
    location: location
    namingConfig: namingConfig
    tags: tags
  }
}

// Deploy Container Apps Environment and Apps
module containerApps './modules/containerApps.bicep' = {
  name: 'containerApps-deployment'
  params: {
    location: location
    containerAppConfig: containerAppConfig
    namingConfig: namingConfig
    tags: tags
    containerAppsSubnetId: containerAppsSubnetId
    managedIdentityId: existingManagedIdentity.id
    logAnalyticsCustomerId: existingLogAnalytics.properties.customerId
    logAnalyticsSharedKey: existingLogAnalytics.listKeys().primarySharedKey
    acrName: existingACR.name
    postgresServerFqdn: existingPostgresServer.properties.fullyQualifiedDomainName
    postgresDatabaseName: databaseConfig.databaseName
    postgresAdminUsername: databaseConfig.adminUsername
    postgresAdminPassword: databaseConfig.adminPassword
    appInsightsConnectionString: existingAppInsights.properties.ConnectionString
  }
  // The deterministic existing references above must wait for regional monitoring creation.
  dependsOn: [
    regionalMonitoring
  ]
}

// Configure APIM APIs and backends (APIM service deployed in Phase 1)
module apimConfiguration './modules/apim-configuration.bicep' = if (configureApiManagement) {
  name: 'apim-configuration'
  scope: resourceGroup(infrastructureResourceGroupName)
  params: {
    containerAppUrl: containerApps.outputs.containerAppUrl
    apimName: existingApim.name
    apiManagementConfig: apiManagementConfig
    // The shared gateway keeps its original Application Insights logger.
    appInsightsName: '${namingPrefix}-ai-${infrastructureUniqueSuffix}'
  }
}

// ============================================================================
// Outputs
// ============================================================================

@description('Container Apps Environment Name')
output containerAppsEnvironmentName string = containerApps.outputs.containerAppEnvName

@description('API Container App Name')
output apiContainerAppName string = containerApps.outputs.containerAppName

@description('API Container App URL')
output apiContainerAppUrl string = containerApps.outputs.containerAppUrl

@description('APIM Gateway URL')
output apimGatewayUrl string = existingApim.properties.gatewayUrl

@description('APIM API URL, or null when the shared APIM configuration was left unchanged')
output apimApiUrl string? = configuredApimApiUrl

@description('Application deployment summary')
output deploymentInfo object = {
  environment: environmentName
  baseName: baseName
  location: location
  phase: 'applications'
  infrastructureResourceGroup: infrastructureResourceGroupName
  containerApps: {
    environmentName: containerApps.outputs.containerAppEnvName
    apiUrl: containerApps.outputs.containerAppUrl
  }
  monitoring: {
    resourceGroup: resourceGroup().name
    logAnalyticsId: existingLogAnalytics.id
    appInsightsId: existingAppInsights.id
  }
  apim: {
    configurationApplied: configureApiManagement
    gatewayUrl: existingApim.properties.gatewayUrl
    apiUrl: configuredApimApiUrl
  }
  nextSteps: concat(
    [
      '1. Test API directly: curl ${containerApps.outputs.containerAppUrl}/health'
    ],
    configureApiManagement ? [
      '2. Test API via APIM: curl -H "Ocp-Apim-Subscription-Key: <SUBSCRIPTION_KEY>" ${configuredApimApiUrl!}/health'
      '3. Get APIM subscription key: az rest --method post --url "$(az apim show --resource-group ${infrastructureResourceGroupName} --name ${existingApim.name} --query id -o tsv)/subscriptions/master/listSecrets?api-version=2023-05-01-preview" --query primaryKey -o tsv'
    ] : [
      '2. Verify database connectivity: curl ${containerApps.outputs.containerAppUrl}/health/ready'
      '3. Stop the original retry loop before redeploying with configureApiManagement=true to configure the shared APIM backend.'
    ]
  )
}
