@description('Location for API Management.')
param location string

@description('Name prefix for resources.')
param prefix string

@description('Publisher email shown on the API Management instance.')
param publisherEmail string

@description('Publisher name shown on the API Management instance.')
param publisherName string

@description('Subnet ID for Premium v2 virtual network injection.')
param apimSubnetId string

@description('Number of Premium v2 units.')
param capacity int = 1

@description('Entra tenant ID that issues user tokens.')
param tenantId string

@description('Client app IDs allowed to call the gateway (plugins).')
param allowedClientAppIds array

@description('Workspace allow-list for routing: workspace ID and private hostname.')
param workspaces array

@description('Workspace ID used when a request names none.')
param defaultWorkspaceId string

@description('Public network access on API Management. Must be Enabled on first deployment; set Disabled when re-running after the private link is approved.')
@allowed(['Enabled', 'Disabled'])
param publicNetworkAccess string = 'Enabled'

@description('Also publish the Databricks SQL MCP server (read-only).')
param deployDatabricksSql bool = false

var defaultHost = first(filter(workspaces, w => w.id == defaultWorkspaceId)).host
var routingMap = {
  default: defaultWorkspaceId
  workspaces: toObject(workspaces, w => w.id, w => w.host)
}
var clientIdXml = join(map(allowedClientAppIds, id => '<application-id>${id}</application-id>'), '\n\t\t\t\t')

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: '${prefix}-appi'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
  }
}

resource apim 'Microsoft.ApiManagement/service@2024-06-01-preview' = {
  name: '${prefix}-apim'
  location: location
  sku: {
    name: 'PremiumV2'
    capacity: capacity
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    publisherEmail: publisherEmail
    publisherName: publisherName
    publicNetworkAccess: publicNetworkAccess
    virtualNetworkType: 'Internal'
    virtualNetworkConfiguration: {
      subnetResourceId: apimSubnetId
    }
  }
}

resource logger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apim
  name: 'appinsights'
  properties: {
    loggerType: 'applicationInsights'
    resourceId: appInsights.id
    credentials: {
      instrumentationKey: appInsights.properties.InstrumentationKey
    }
  }
}

resource nvTenant 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'entra-tenant-id'
  properties: {
    displayName: 'entra-tenant-id'
    value: tenantId
  }
}

resource nvWorkspaces 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'genie-workspaces'
  properties: {
    displayName: 'genie-workspaces'
    value: string(routingMap)
  }
}

resource genieBackend 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: 'databricks-genie-one'
  properties: {
    protocol: 'http'
    url: 'https://${defaultHost}/ai-gateway/mcp-services/system.ai.genie_one_mcp'
  }
}

// One MCP server for both plugins. The policy sends every call under ai-gateway/mcp-services to Genie,
// so /ai-gateway/mcp-services/system.ai.genie_one_mcp (the path the Databricks Genie plugin calls) works as is.
#disable-next-line BCP037 BCP036
resource genieMcp 'Microsoft.ApiManagement/service/apis@2025-09-01-preview' = {
  parent: apim
  name: 'genie-one-mcp'
  properties: {
    type: 'mcp'
    displayName: 'Genie One MCP'
    description: 'Genie One for Microsoft 365 Copilot and Cowork.'
    path: 'ai-gateway/mcp-services'
    protocols: ['https']
    subscriptionRequired: false
    #disable-next-line BCP037
    backendId: genieBackend.name
  }
}

resource genieMcpPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: genieMcp
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: replace(loadTextContent('../policies/genie-one-mcp.xml'), '__CLIENT_APP_IDS__', clientIdXml)
  }
  dependsOn: [nvTenant, nvWorkspaces]
}

resource genieMcpDiag 'Microsoft.ApiManagement/service/apis/diagnostics@2024-05-01' = {
  parent: genieMcp
  name: 'applicationinsights'
  properties: {
    loggerId: logger.id
    alwaysLog: 'allErrors'
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    verbosity: 'information'
    frontend: {
      request: {
        headers: ['User-Agent', 'X-Databricks-Org-Id']
        body: { bytes: 0 }
      }
      response: {
        headers: []
        body: { bytes: 0 }
      }
    }
  }
}

resource sqlBackend 'Microsoft.ApiManagement/service/backends@2024-05-01' = if (deployDatabricksSql) {
  parent: apim
  name: 'databricks-sql'
  properties: {
    protocol: 'http'
    url: 'https://${defaultHost}'
  }
}

#disable-next-line BCP037 BCP036
resource sqlMcp 'Microsoft.ApiManagement/service/apis@2025-09-01-preview' = if (deployDatabricksSql) {
  parent: apim
  name: 'databricks-sql'
  properties: {
    type: 'mcp'
    displayName: 'Databricks SQL MCP'
    description: 'Read-only Databricks SQL for Microsoft 365 Copilot and Cowork.'
    path: 'databricks-sql'
    protocols: ['https']
    subscriptionRequired: false
    #disable-next-line BCP037
    backendId: 'databricks-sql'
  }
  dependsOn: [sqlBackend]
}

resource sqlMcpPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = if (deployDatabricksSql) {
  parent: sqlMcp
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: replace(loadTextContent('../policies/databricks-sql-mcp.xml'), '__CLIENT_APP_IDS__', clientIdXml)
  }
  dependsOn: [nvTenant]
}

output apimId string = apim.id
output apimName string = apim.name
output gatewayHostname string = replace(apim.properties.gatewayUrl, 'https://', '')
