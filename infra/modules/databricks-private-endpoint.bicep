@description('Location for the private endpoint.')
param location string

@description('Name prefix for resources.')
param prefix string

@description('Virtual network ID to link the private DNS zone to.')
param vnetId string

@description('Subnet ID for the private endpoint.')
param subnetId string

@description('Databricks workspaces to reach privately: resource ID and short name.')
param workspaces array

resource dnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.azuredatabricks.net'
  location: 'global'
}

resource dnsLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: dnsZone
  name: '${prefix}-dbx-link'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetId
    }
  }
}

resource pe 'Microsoft.Network/privateEndpoints@2024-05-01' = [for ws in workspaces: {
  name: '${prefix}-pe-dbx-${ws.name}'
  location: location
  properties: {
    subnet: {
      id: subnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'databricks-ui-api'
        properties: {
          privateLinkServiceId: ws.resourceId
          groupIds: ['databricks_ui_api']
        }
      }
    ]
  }
}]

resource peDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = [for (ws, i) in workspaces: {
  parent: pe[i]
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'databricks'
        properties: {
          privateDnsZoneId: dnsZone.id
        }
      }
    ]
  }
}]
