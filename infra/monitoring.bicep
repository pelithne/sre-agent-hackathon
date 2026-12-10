// Deploy application monitoring without modifying the app, its secrets, or networking.
targetScope = 'resourceGroup'

import { ResourceTags } from './modules/types.bicep'

@description('Region for Log Analytics and Application Insights')
param location string = resourceGroup().location

@description('Base name matching the existing application deployment')
@minLength(3)
@maxLength(15)
param baseName string

@description('Environment name matching the existing application deployment')
@minLength(2)
@maxLength(10)
param environmentName string = 'dev'

@description('Tags to apply to monitoring resources')
param tags ResourceTags = {
  Environment: environmentName
  ManagedBy: 'Bicep'
  Project: 'SRE-Agent-Hackathon'
}

var namingConfig = {
  baseName: baseName
  environmentName: environmentName
  uniqueSuffix: uniqueString(resourceGroup().id)
  namingPrefix: '${baseName}-${environmentName}'
}

module monitoring './modules/monitoring.bicep' = {
  name: 'monitoring-deployment'
  params: {
    location: location
    namingConfig: namingConfig
    tags: tags
  }
}

@description('Log Analytics workspace resource ID')
output logAnalyticsId string = monitoring.outputs.logAnalyticsId

@description('Log Analytics workspace name')
output logAnalyticsName string = monitoring.outputs.logAnalyticsName

@description('Log Analytics workspace customer ID')
output logAnalyticsCustomerId string = monitoring.outputs.logAnalyticsCustomerId

@description('Application Insights resource ID')
output appInsightsId string = monitoring.outputs.appInsightsId

@description('Application Insights component name')
output appInsightsName string = monitoring.outputs.appInsightsName
