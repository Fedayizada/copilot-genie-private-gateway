# Copilot Genie Private Gateway

Use Azure Databricks Genie in Microsoft 365 Copilot and Copilot Cowork while keeping your Databricks workspace private.

**The challenge:** Copilot and Cowork require a publicly accessible HTTPS endpoint to connect to remote MCP servers. When you disable public network access to Databricks, they can't connect directly to Genie.

**The solution:** Azure Front Door provides the public HTTPS endpoint. Azure API Management (APIM) connects privately to Databricks. Each user signs in with Microsoft Entra ID, and APIM forwards their token to Databricks so Unity Catalog can enforce their existing data permissions.

You can use the same architecture to expose other private MCP services to internal and external clients.

![Reference architecture](docs/architecture.png)

## How clients reach the gateway

- **External clients** such as Copilot and Cowork call a public HTTPS endpoint on Azure Front Door. Front Door reaches APIM over Private Link. The Bicep deploys this path.
- **Internal clients** can reach APIM directly over a private network. For this path, add an APIM private endpoint and configure private DNS for your clients.

In both cases, APIM reaches Databricks over a private endpoint. The workspace stays private.

## Using another private MCP server

Reuse the gateway, network, monitoring and Front Door setup. Add an APIM backend and MCP path for your service, configure private connectivity and DNS, and match the token audience and authentication flow to the service. Replace the Genie workspace routing and chart workaround with any policies your service needs.

## What gets deployed

| Resource | Purpose |
|---|---|
| Virtual network, API Management subnet (delegated) and private endpoint subnet | Private network for the gateway |
| Private endpoint and private DNS zone `privatelink.azuredatabricks.net` | Private path from the gateway to each Databricks workspace |
| API Management **Premium v2**, injected into the virtual network | The AI Gateway |
| Genie One MCP server on the gateway, at `/ai-gateway/mcp-services/system.ai.genie_one_mcp` | One MCP endpoint for every option |
| Sign-in discovery API at `/.well-known/oauth-protected-resource` (optional) | Lets MCP clients such as VS Code ask users to sign in |
| Databricks SQL MCP server (optional), read-only | Direct SQL alongside Genie |
| Azure Front Door **Premium** with WAF, connected to the gateway over Private Link | The only public entry point |
| Application Insights | Gateway logs: request IDs, routing and failures |

You bring an existing Azure Databricks workspace with Genie One enabled, deployed with VNet injection and public access turned off.

## Three ways to connect

All three options use the same gateway and the same MCP server.

**Option 1: the Databricks Genie plugin.** Databricks publishes **Azure Databricks Genie Plugin** in the Cowork catalogue (Public Preview, see the [Databricks docs](https://learn.microsoft.com/en-us/azure/databricks/integrations/msft-cowork)).
- Users install it and connect with **Server hostname** set to your Front Door hostname (no `https://`), plus the **Workspace ID** they want.
- The plugin sends the Workspace ID in the `X-Databricks-Org-Id` header, and the gateway routes on it.

**Option 2: your own plugin.** Build and publish your own plugin with [Work IQ Dev Tools](https://microsoft.github.io/wiqd/getting-started/quickstart/). This gives you full control, including your own skills that teach Copilot and Cowork how your organization uses its data.
- Create an Entra app registration with the redirect URI `https://teams.microsoft.com/api/platform/v1.0/oAuthRedirect` and the Azure Databricks `user_impersonation` permission (with admin consent).
- Register it in the Teams Developer Portal as an OAuth client.
- Point the plugin's connector at `https://<front-door-host>/ai-gateway/mcp-services/system.ai.genie_one_mcp`.
- Pass the app's client ID to the deployment as `customPluginClientId`.

**Option 3: MCP clients that sign users in themselves,** such as VS Code and the GitHub Copilot CLI. Users add the MCP server URL with no token or header. The client asks them to sign in with Entra the first time they connect.
- Leave `enableMcpClientSignIn` set to `true` (the default).
- Add `https://<front-door-host>/ai-gateway/mcp-services/system.ai.genie_one_mcp` as an HTTP MCP server, for example in `.vscode/mcp.json` or with `/mcp add` in the Copilot CLI.
- See [Sign-in for MCP clients](#sign-in-for-mcp-clients) for how it works.

### Which option to use

| | Option 1: Databricks plugin | Option 2: your own plugin | Option 3: MCP clients |
|---|---|---|---|
| **Where users work** | Microsoft 365 Copilot and Cowork | Microsoft 365 Copilot and Cowork | VS Code, GitHub Copilot CLI and other MCP clients |
| **Who it suits** | Business users who want Genie answers quickly | Organizations that want their own skills, branding and control | Developers, data engineers and admins |
| **What you build** | Nothing. Install it from the Cowork catalogue | A plugin package, an Entra app and a Teams Developer Portal OAuth registration | Nothing. Users add one URL |
| **Who maintains it** | Databricks | You | The client's publisher |
| **Sign-in** | The plugin signs the user in | Your Entra app signs the user in | The client signs the user in after the gateway's 401 |
| **Good for** | Getting started, and most business use | Production rollouts with your own guidance for Copilot | Testing the gateway, and day-to-day use by technical teams |

All three use the same MCP server, the same policy and the same user token checks. You can turn on any combination.

## Deploy

> **Cost:** This sample creates billable resources, including APIM Premium v2 and Front Door Premium. Use a dedicated resource group so you can remove them together. Review network access and authentication before using the sample in your environment.

**Prerequisites**
- Azure CLI with Bicep and PowerShell for step 3. Owner or Contributor plus Network Contributor on the target resource group.
- The `Microsoft.Databricks` resource provider registered in the deployment subscription (`az provider register --namespace Microsoft.Databricks`). It's required for the private endpoint, even when the workspace is in another subscription.
- The Databricks workspace's resource ID, workspace ID and hostname (`adb-<workspace-id>.<n>.azuredatabricks.net`).

**1. Set your parameters** in [infra/main.bicepparam](infra/main.bicepparam):

| Parameter | What to set |
|---|---|
| `prefix` | Short name prefix, for example `contoso-genie` |
| `publisherEmail`, `publisherName` | Shown on the API Management instance |
| `workspaces` | One entry per workspace: `name`, `id`, `host`, `resourceId`. The first is the default. |
| `allowDatabricksGeniePlugin` | `true` for Option 1 |
| `customPluginClientId` | Your plugin's Entra app client ID, for Option 2 |
| `enableMcpClientSignIn` | `true` for Option 3. Allows the VS Code client app and publishes the sign-in discovery API |
| `publicHostname` | Your custom domain on Front Door, if you add one. Leave empty to use the Front Door endpoint hostname |
| `deployDatabricksSql` | `true` to add the read-only SQL MCP server |
| `existingVnetName` | Use an existing virtual network instead of creating one |
| `createDatabricksPrivateEndpoints` | `false` if private endpoints to the workspaces already exist |
| `wafMode` | Start with `Detection`, then switch to `Prevention` |
| `apimPublicNetworkAccess` | Leave `Enabled` for the first deployment. Set `Disabled` after step 3, so re-running the template keeps the gateway private. |

**2. Deploy**

```bash
az group create -n rg-genie-gateway -l canadacentral
az deployment group create -g rg-genie-gateway -f infra/main.bicep -p infra/main.bicepparam
```

API Management Premium v2 takes about 30–45 minutes to create, and turning off its public access takes a while longer.

**3. Finish the private connection.** In the Azure portal, open your APIM instance's private endpoint connections. Verify the request belongs to your Front Door deployment and copy its **connection name**. If you can't identify it, stop here.

The script approves that connection, re-saves the Front Door route and turns off public access to APIM. Use your deployed names:

```powershell
./scripts/approve-private-link.ps1 -ResourceGroup rg-genie-gateway -ApimName contoso-genie-apim `
    -FrontDoorProfile contoso-genie-afd -FrontDoorEndpoint contoso-genie-gw `
    -ConnectionName '<verified-connection-name>'
```

After this step, set `apimPublicNetworkAccess = 'Disabled'` in your parameter file. API Management only accepts that once a private endpoint exists, and leaving it `Enabled` would turn public access back on the next time you deploy.

**4. Grant Genie One access in Databricks.** Users need workspace access, `USE CATALOG` on `system`, `USE SCHEMA` on `system.ai`, and `EXECUTE` on `system.ai.genie_one_mcp`. See [scripts/grant-genie-access.sql](scripts/grant-genie-access.sql).

**5. Connect.** Use the `genieMcpUrl` or `frontDoorHostname` deployment output with any of the options above.

**Clean up:** When you're done, delete the resource group only if it contains just the sample resources: `az group delete -n rg-genie-gateway`.

## Sign-in for MCP clients

MCP clients such as VS Code and the GitHub Copilot CLI can sign users in by themselves, following the [MCP authorization spec](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization):

1. The client calls the MCP server with no token.
2. The gateway answers `401` with `WWW-Authenticate: Bearer`.
3. The client looks up the sign-in details on the host it called, at `/.well-known/oauth-protected-resource/ai-gateway/mcp-services/system.ai.genie_one_mcp` and then `/.well-known/oauth-protected-resource`. The gateway answers both with the Entra tenant and the Azure Databricks `user_impersonation` scope.
4. The client signs the user in with Entra and gets a token for Azure Databricks.
5. The client calls again with that token, and the gateway checks it like any other.

VS Code and the Copilot CLI sign in as Microsoft's VS Code app (`aebc6443-996d-45c2-90f0-388ff96faa56`), which is already allowed to request Azure Databricks tokens. You don't register an app. The deployment adds that app ID to the allowed list when `enableMcpClientSignIn` is `true`. Other clients need their own client app ID added.

**Why the 401 has no `resource_metadata`.** The MCP spec lets the 401 point to the sign-in details with `resource_metadata`. API Management rewrites that value to its own hostname, which is private here, so clients couldn't reach it. Leaving it out makes clients look up the sign-in details on the public host they called.

**The public hostname is written into the sign-in details.** API Management only sees its own hostname, so the deployment sets the `resource` value from the Front Door hostname, or from `publicHostname` if you use a custom domain. Redeploy if that hostname changes.

**Check it:**

```bash
# A call with no token returns 401 and WWW-Authenticate: Bearer
curl -i -X POST https://<front-door-host>/ai-gateway/mcp-services/system.ai.genie_one_mcp -H "Content-Type: application/json" -d '{}'

# The sign-in details
curl https://<front-door-host>/.well-known/oauth-protected-resource
```

## How the gateway works

[docs/apim-configuration.md](docs/apim-configuration.md) explains the setup and walks through each policy section by section:

0. **Sign-in prompt:** a call with no token gets a plain `401`, so MCP clients can sign the user in. See [Sign-in for MCP clients](#sign-in-for-mcp-clients).
1. **Token check:** `validate-azure-ad-token` accepts only your tenant, the Azure Databricks audience and the client apps you allow.
2. **Token pass-through:** the user's own token goes on to Databricks.
3. **Workspace routing:** an allow-list in the `genie-workspaces` named value maps workspace IDs to private hostnames. Unlisted IDs get a "workspace not enabled" error.
4. **Chart widget workaround:** see the known issue below.
5. **Streaming:** replies stream back as they arrive.

No subscription keys are used. Access is controlled by the user's Entra token.

**Adding a workspace:** add an entry to `workspaces` and redeploy. This creates its private endpoint and updates the routing allow-list.

## Known issue: Genie chart widget in Cowork

Genie One's interactive chart widget can show *"couldn't load"* or *"Unknown tool: view_poll_response"* in Cowork. This affects both plugin options.

When Cowork uses MCP protocol `2026-07-28` with Genie One, text answers come through. The widget's follow-up calls leave out `protocolVersion` and `clientCapabilities`, and Genie One rejects them. The Genie One policy includes a section that fills in those fields on the widget's calls. Remove it once the issue is fixed at the source.

## Notes

- **Front Door WAF:** the default rule set can flag SQL text in MCP request bodies. Run in `Detection` first, review the WAF logs, add exclusions where needed, then switch to `Prevention`.
- **Allow-listing:** to restrict Front Door to Microsoft 365 Copilot traffic, use the static egress IPs Microsoft publishes for Copilot MCP calls ([Federated connectors network requirements](https://learn.microsoft.com/en-us/microsoft-365/copilot/connectors/federated-connectors-network-requirements)).
- **Internal clients** such as in-house agents can reach the same gateway through their own private endpoint to API Management.
- **API versions:** the MCP server resources use API Management API version `2025-09-01-preview`.

## Sources

- [Genie One MCP server](https://learn.microsoft.com/en-us/azure/databricks/agents/mcp-tools/genie-mcp)
- [MCP authorization specification](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization)
- [Secure an MCP server with Microsoft Entra ID](https://learn.microsoft.com/en-us/entra/agent-id/secure-mcp-server-with-entra-id)
- [Azure Databricks Genie plugin for Microsoft Copilot Cowork](https://learn.microsoft.com/en-us/azure/databricks/integrations/msft-cowork)
- [Expose an existing MCP server in API Management](https://learn.microsoft.com/en-us/azure/api-management/expose-existing-mcp-server)
- [Inject API Management Premium v2 into a virtual network](https://learn.microsoft.com/en-us/azure/api-management/inject-vnet-v2)
- [Connect Front Door Premium to API Management with Private Link](https://learn.microsoft.com/en-us/azure/frontdoor/standard-premium/how-to-enable-private-link-apim)
- [Configure remote MCP servers for Microsoft 365 Copilot plugins](https://learn.microsoft.com/en-us/plugins/configure-plugin-mcp-servers)
- [MCP apps plugin author guide for Cowork](https://learn.microsoft.com/en-us/copilot/cowork/mcp-apps-support)

## License

MIT
