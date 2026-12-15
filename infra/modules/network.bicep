@description('Location for all network resources.')
param location string

@description('Name prefix for resources.')
param prefix string

@description('Existing virtual network name. Leave empty to create a new one.')
param existingVnetName string = ''

@description('Address space for a new virtual network.')
param vnetAddressPrefix string = '10.50.0.0/16'

@description('Subnet for API Management Premium v2 injection. Minimum /27, /24 recommended.')
param apimSubnetPrefix string = '10.50.1.0/24'

@description('Subnet for private endpoints.')
param privateEndpointSubnetPrefix string = '10.50.2.0/27'

var vnetName = empty(existingVnetName) ? '${prefix}-vnet' : existingVnetName

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: '${prefix}-apim-nsg'
  location: location
  properties: {
    securityRules: [
      {
        name: 'AllowHttpsFromVnet'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '443'
        }
      }
      {
        name: 'AllowLoadBalancer'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = if (empty(existingVnetName)) {
  name: vnetName
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [vnetAddressPrefix]
    }
  }
}

resource vnetRef 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: vnetName
}

resource apimSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  parent: vnetRef
  name: 'snet-apim'
  properties: {
    addressPrefix: apimSubnetPrefix
    networkSecurityGroup: {
      id: nsg.id
    }
    delegations: [
      {
        name: 'apim'
        properties: {
          serviceName: 'Microsoft.ApiManagement/service'
        }
      }
    ]
  }
  dependsOn: [vnet]
}

resource peSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  parent: vnetRef
  name: 'snet-private-endpoints'
  properties: {
    addressPrefix: privateEndpointSubnetPrefix
  }
  dependsOn: [apimSubnet]
}

output vnetId string = vnetRef.id
output apimSubnetId string = apimSubnet.id
output privateEndpointSubnetId string = peSubnet.id
