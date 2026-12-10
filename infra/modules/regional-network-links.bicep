targetScope = 'resourceGroup'

import { ResourceTags } from './types.bicep'

@description('Existing infrastructure VNet containing PostgreSQL')
param infrastructureVnetName string

@description('Existing PostgreSQL private DNS zone')
param postgresDnsZoneName string

@description('New regional VNet resource ID')
param regionalVnetId string

@description('Unique link name for the regional deployment')
param linkName string

@description('Tags for the private DNS link')
param tags ResourceTags

resource infrastructureVnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: infrastructureVnetName
}

resource postgresDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  name: postgresDnsZoneName
}

resource regionalPeering 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-07-01' = {
  parent: infrastructureVnet
  name: linkName
  properties: {
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: false
    allowGatewayTransit: false
    useRemoteGateways: false
    remoteVirtualNetwork: {
      id: regionalVnetId
    }
  }
}

resource postgresDnsLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: postgresDnsZone
  name: linkName
  location: 'global'
  tags: tags
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: regionalVnetId
    }
  }
}
