using './main.bicep'

param prefix = 'contoso-genie'
param publisherEmail = 'platform-team@contoso.com'
param publisherName = 'Contoso'

param workspaces = [
  {
    name: 'analytics'
    id: '1234567890123456'
    host: 'adb-1234567890123456.7.azuredatabricks.net'
    resourceId: '/subscriptions/<subscription-id>/resourceGroups/<rg>/providers/Microsoft.Databricks/workspaces/<workspace-name>'
  }
]

param allowDatabricksGeniePlugin = true
param customPluginClientId = ''
param enableMcpClientSignIn = true
param publicHostname = ''
param deployDatabricksSql = false
param wafMode = 'Detection'

// Set to 'Disabled' after running scripts/approve-private-link.ps1, before re-running the deployment.
param apimPublicNetworkAccess = 'Enabled'
