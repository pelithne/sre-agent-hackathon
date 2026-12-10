targetScope = 'resourceGroup'

import { NamingConfig, ResourceTags } from './types.bicep'

@description('Region for the new Container Apps network')
param location string

@description('Naming configuration for the regional deployment')
param namingConfig NamingConfig

@description('Tags to apply to the regional resources')
param tags ResourceTags

@description('Regional VNet address space, which must not overlap the infrastructure VNet')
param vnetAddressPrefix string

@description('Dedicated Container Apps subnet within the regional VNet')
param containerAppsSubnetPrefix string

@description('Resource group containing the existing infrastructure')
param infrastructureResourceGroupName string

@description('Existing VNet containing the PostgreSQL server')
param infrastructureVnetName string

@description('Existing PostgreSQL private DNS zone')
param postgresDnsZoneName string

resource infrastructureVnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: infrastructureVnetName
  scope: resourceGroup(infrastructureResourceGroupName)
}

resource containerAppsNsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = {
  name: '${namingConfig.namingPrefix}-container-apps-nsg'
  location: location
  tags: tags
  properties: {
    securityRules: []
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' = {
  name: '${namingConfig.namingPrefix}-vnet'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        vnetAddressPrefix
      ]
    }
    subnets: [
      {
        name: 'container-apps-subnet'
        properties: {
          addressPrefix: containerAppsSubnetPrefix
          networkSecurityGroup: {
            id: containerAppsNsg.id
          }
          delegations: [
            {
              name: 'Microsoft.App.environments'
              properties: {
                serviceName: 'Microsoft.App/environments'
              }
            }
          ]
        }
      }
    ]
  }
}

resource infrastructurePeering 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-07-01' = {
  parent: vnet
  name: '${namingConfig.namingPrefix}-infrastructure'
  properties: {
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: false
    allowGatewayTransit: false
    useRemoteGateways: false
    remoteVirtualNetwork: {
      id: infrastructureVnet.id
    }
  }
}

module infrastructureLinks './regional-network-links.bicep' = {
  name: 'regional-links-${namingConfig.namingPrefix}-${namingConfig.uniqueSuffix}'
  scope: resourceGroup(infrastructureResourceGroupName)
  params: {
    infrastructureVnetName: infrastructureVnetName
    postgresDnsZoneName: postgresDnsZoneName
    regionalVnetId: vnet.id
    linkName: '${namingConfig.namingPrefix}-regional-${namingConfig.uniqueSuffix}'
    tags: tags
  }
  // Serialize the two peering operations to avoid concurrent VNet updates.
  dependsOn: [
    infrastructurePeering
  ]
}

@description('Regional Container Apps subnet; deployment completion also ensures peering and DNS links exist')
output containerAppsSubnetId string = '${vnet.id}/subnets/container-apps-subnet'
