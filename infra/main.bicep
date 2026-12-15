targetScope = 'resourceGroup'

@description('Location for regional resources.')
param location string = resourceGroup().location

@description('Short name prefix for all resources, for example contoso-genie.')
@maxLength(20)
param prefix string

@description('Publisher email for API Management.')
param publisherEmail string

@description('Publisher name for API Management.')
param publisherName string

@description('Entra tenant ID that issues user tokens. Defaults to this subscription\'s tenant.')
param tenantId string = subscription().tenantId

@description('Databricks workspaces to expose. Each item: { name, id (workspace ID), host (adb-<id>.<n>.azuredatabricks.net), resourceId }. The first one is the default.')
param workspaces array

@description('Allow the Databricks Genie plugin from the Cowork catalogue (Option 1).')
param allowDatabricksGeniePlugin bool = true

@description('Client app ID of your own plugin\'s Entra app (Option 2). Leave empty if you only use Option 1.')
param customPluginClientId string = ''

@description('Let MCP clients such as VS Code and the Copilot CLI ask the user to sign in (Option 3). Adds the VS Code client app and the sign-in discovery API.')
param enableMcpClientSignIn bool = true

@description('Public hostname users call, if you put a custom domain on Front Door. Leave empty to use the Front Door endpoint hostname.')
param publicHostname string = ''

@description('Existing virtual network name to use. Leave empty to create a new one.')
param existingVnetName string = ''

@description('Address space for a new virtual network.')
param vnetAddressPrefix string = '10.50.0.0/16'

@description('Subnet for API Management injection. Minimum /27.')
param apimSubnetPrefix string = '10.50.1.0/24'

@description('Subnet for private endpoints.')
param privateEndpointSubnetPrefix string = '10.50.2.0/27'

@description('Create private endpoints to the Databricks workspaces. Set false if they already exist and resolve from this network.')
param createDatabricksPrivateEndpoints bool = true

@description('Also publish the read-only Databricks SQL MCP server.')
param deployDatabricksSql bool = false

@description('Public network access on API Management. Leave Enabled for the first deployment. After running scripts/approve-private-link.ps1, set Disabled so re-running this template keeps the gateway private.')
@allowed(['Enabled', 'Disabled'])
param apimPublicNetworkAccess string = 'Enabled'

@description('Front Door WAF mode.')
@allowed(['Detection', 'Prevention'])
param wafMode string = 'Detection'

var databricksGeniePluginAppId = '52b90912-65f8-443d-8d08-a41b45c6e553'
// Microsoft's own app that VS Code and the Copilot CLI sign users in with
var vsCodeAppId = 'aebc6443-996d-45c2-90f0-388ff96faa56'
var allowedClientAppIds = concat(
  allowDatabricksGeniePlugin ? [databricksGeniePluginAppId] : [],
  empty(customPluginClientId) ? [] : [customPluginClientId],
  enableMcpClientSignIn ? [vsCodeAppId] : []
)

module network 'modules/network.bicep' = {
  name: 'network'
  params: {
    location: location
    prefix: prefix
    existingVnetName: existingVnetName
    vnetAddressPrefix: vnetAddressPrefix
    apimSubnetPrefix: apimSubnetPrefix
    privateEndpointSubnetPrefix: privateEndpointSubnetPrefix
  }
}

module databricksPe 'modules/databricks-private-endpoint.bicep' = if (createDatabricksPrivateEndpoints) {
  name: 'databricks-private-endpoint'
  params: {
    location: location
    prefix: prefix
    vnetId: network.outputs.vnetId
    subnetId: network.outputs.privateEndpointSubnetId
    workspaces: workspaces
  }
}

module apim 'modules/apim.bicep' = {
  name: 'ai-gateway'
  params: {
    location: location
    prefix: prefix
    publisherEmail: publisherEmail
    publisherName: publisherName
    apimSubnetId: network.outputs.apimSubnetId
    tenantId: tenantId
    allowedClientAppIds: allowedClientAppIds
    workspaces: workspaces
    defaultWorkspaceId: workspaces[0].id
    deployDatabricksSql: deployDatabricksSql
    publicNetworkAccess: apimPublicNetworkAccess
  }
}

module frontDoor 'modules/frontdoor.bicep' = {
  name: 'front-door'
  params: {
    prefix: prefix
    apimId: apim.outputs.apimId
    apimGatewayHostname: apim.outputs.gatewayHostname
    apimLocation: location
    wafMode: wafMode
  }
}

var gatewayHostname = empty(publicHostname) ? frontDoor.outputs.frontDoorHostname : publicHostname

module mcpSignIn 'modules/mcp-sign-in.bicep' = if (enableMcpClientSignIn) {
  name: 'mcp-sign-in'
  params: {
    apimName: apim.outputs.apimName
    publicHostname: gatewayHostname
  }
}

output apimName string = apim.outputs.apimName
output frontDoorHostname string = frontDoor.outputs.frontDoorHostname
output genieMcpUrl string = 'https://${gatewayHostname}/ai-gateway/mcp-services/system.ai.genie_one_mcp'
