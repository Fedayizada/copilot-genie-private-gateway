@description('API Management instance name.')
param apimName string

@description('Public hostname clients call, for example the Front Door endpoint or your custom domain.')
param publicHostname string

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

// Sign-in discovery for MCP clients such as VS Code and the Copilot CLI.
// A call with no token gets a plain 401. The client then looks up both addresses below on the host it called.
resource prmApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apim
  name: 'oauth-protected-resource'
  properties: {
    displayName: 'OAuth protected resource metadata'
    path: '.well-known'
    protocols: ['https']
    subscriptionRequired: false
  }
}

resource prmRoot 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: prmApi
  name: 'get-prm'
  properties: {
    displayName: 'Get protected resource metadata'
    method: 'GET'
    urlTemplate: '/oauth-protected-resource'
  }
}

resource prmPath 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: prmApi
  name: 'get-prm-path'
  properties: {
    displayName: 'Get protected resource metadata for an MCP path'
    method: 'GET'
    urlTemplate: '/oauth-protected-resource/*'
  }
}

resource prmPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: prmApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: replace(loadTextContent('../policies/oauth-protected-resource.xml'), '__RESOURCE__', 'https://${publicHostname}/ai-gateway/mcp-services/system.ai.genie_one_mcp')
  }
}
