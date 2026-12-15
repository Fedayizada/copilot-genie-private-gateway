# API Management configuration for Genie in Copilot and Cowork

This page explains how the AI Gateway (Azure API Management) is set up by this sample, and walks through each policy section by section. The policy files are in [infra/policies](../infra/policies). The Bicep in [infra](../infra) creates everything described here.

Values in `{{double-braces}}` are API Management named values. The Bicep creates them from your parameters, and fills in the allowed client apps where the policies show `__CLIENT_APP_IDS__`. Two IDs are fixed for everyone:

- `2ff814a6-3304-4ab8-85cb-cd0e6f879c1d` is the Azure Databricks resource (the token audience).
- `52b90912-65f8-443d-8d08-a41b45c6e553` is the client app of the Databricks Genie plugin for Cowork.
- `aebc6443-996d-45c2-90f0-388ff96faa56` is Microsoft's VS Code app, which VS Code and the GitHub Copilot CLI sign users in with.

## What gets created

| Item | Type | Address users and plugins call | Used by |
|---|---|---|---|
| Genie One MCP | MCP server | `https://<gateway-host>/ai-gateway/mcp-services/system.ai.genie_one_mcp` | Every option: the Databricks Genie plugin, your own plugin and MCP clients |
| OAuth protected resource metadata (optional) | HTTP API | `https://<gateway-host>/.well-known/oauth-protected-resource` | MCP clients that sign users in themselves |
| Databricks SQL MCP (optional) | MCP server | `https://<gateway-host>/databricks-sql/mcp` | Your own plugin, if you also want SQL |

One Genie One MCP server serves both plugins. It uses the same path as Databricks' own Genie One endpoint, which is the path the Databricks Genie plugin always calls. Your own plugin's connector can use the same address, so there's one URL to manage.

Both servers have **subscription required turned off**. Access is controlled by the user's Entra token, which every request already carries. The plugins send that token and nothing else, so they have no way to send an API Management subscription key.

### Named values

| Name | Example value | Used for |
|---|---|---|
| `entra-tenant-id` | Your Entra tenant ID | Token validation |
| `genie-workspaces` | `{"default":"<workspace-id>","workspaces":{"<workspace-id>":"adb-<workspace-id>.<n>.azuredatabricks.net"}}` | Workspace routing |

To add a workspace, add a line under `workspaces` in `genie-workspaces`. The workspace also needs a private endpoint and private DNS that API Management can reach.

### Backends

| Name | URL |
|---|---|
| `databricks-genie-one` | `https://<workspace-host>/ai-gateway/mcp-services/system.ai.genie_one_mcp` |
| `databricks-sql` | `https://<workspace-host>` |

## The Genie One MCP server

**Setup**

- Create the backend `databricks-genie-one` with the Genie One URL above.
- Create an MCP server of the "existing MCP server" kind, linked to that backend, with **path** `ai-gateway/mcp-services`.

  The policy sends every call under that path to Genie, so `.../ai-gateway/mcp-services/system.ai.genie_one_mcp` (the path the Databricks Genie plugin calls) works with no extra endpoint setting.
- Subscription required: off
- Policy: [infra/policies/genie-one-mcp.xml](../infra/policies/genie-one-mcp.xml)

**What the plugins send**

- `Authorization: Bearer <user's Entra token for Azure Databricks>`
- `X-Databricks-Org-Id: <workspace ID>`, from the Databricks plugin when the user enters a Workspace ID
- The MCP request itself as JSON

### Policy, section by section

**0. Ask MCP clients to sign in**

```xml
<choose>
  <when condition="@(!context.Request.Headers.ContainsKey("Authorization"))">
    <return-response>
      <set-status code="401" reason="Unauthorized" />
      <set-header name="WWW-Authenticate" exists-action="override">
        <value>Bearer</value>
      </set-header>
    </return-response>
  </when>
</choose>
```

A call with no token gets a `401` with `WWW-Authenticate: Bearer`. MCP clients such as VS Code read this as "sign in first". They then look up the sign-in details on the host they called, which the [OAuth protected resource metadata API](#the-oauth-protected-resource-metadata-api) serves.

The header leaves out `resource_metadata` on purpose. API Management rewrites that value to its own hostname and the API's path, and that hostname is private here. The plugins always send a token, so they never see this `401`.

**1. Check the user's token**

```xml
<validate-azure-ad-token tenant-id="{{entra-tenant-id}}" header-name="Authorization" ...>
  <client-application-ids>
    <application-id>52b90912-65f8-443d-8d08-a41b45c6e553</application-id>
    <application-id><your plugin's client ID></application-id>
    <application-id>aebc6443-996d-45c2-90f0-388ff96faa56</application-id>
  </client-application-ids>
  <audiences>
    <audience>2ff814a6-3304-4ab8-85cb-cd0e6f879c1d</audience>
  </audiences>
</validate-azure-ad-token>
```

API Management reads the `Authorization` header and checks the token with Entra ID. It must:
- be issued by your tenant;
- be meant for Azure Databricks (the audience);
- come from one of the allowed client apps.

Anything else gets a `401` here and never reaches Databricks. The Bicep writes in only the apps you allow: `allowDatabricksGeniePlugin`, `customPluginClientId` and `enableMcpClientSignIn`.

**2. Pass the same token on**

```xml
<set-header name="Authorization" exists-action="override">
  <value>@(context.Request.Headers.GetValueOrDefault("Authorization"))</value>
</set-header>
```

This keeps the user's own token on the request to Databricks. Databricks then applies that user's Unity Catalog permissions. API Management adds no credentials of its own.

**3. Pick the workspace**

```xml
<set-variable name="genieWorkspaces" value="{{genie-workspaces}}" />
<set-variable name="genieHost" value="@{
  var cfg = JObject.Parse((string)context.Variables["genieWorkspaces"]);
  var id = context.Request.Headers.GetValueOrDefault("X-Databricks-Org-Id", "").Trim();
  if (id == "") { id = (string)cfg["default"]; }
  var host = cfg["workspaces"]?[id];
  return host == null ? "" : (string)host;
}" />
```

- The first line loads the allow-list from the named value.
- The second reads the workspace ID from `X-Databricks-Org-Id`. With no header it uses the `default` workspace. It then looks the ID up in `workspaces` and keeps the matching private hostname. An ID that isn't listed leaves the hostname empty.

```xml
<choose>
  <when condition="@(string.IsNullOrEmpty((string)context.Variables["genieHost"]))">
    <return-response> ... 403 "This Databricks workspace isn't enabled on this gateway." ... </return-response>
  </when>
</choose>
```

With no hostname, API Management stops and returns `403` with a readable error in MCP format. The plugin shows that message to the user.

```xml
<set-backend-service base-url="@("https://" + (string)context.Variables["genieHost"] + "/ai-gateway/mcp-services/system.ai.genie_one_mcp")" />
```

This sends the call to Genie One on the chosen workspace. It gives the full Genie One address, because an MCP server forwards to its backend URL as is. Only hosts in the list are ever used, so the gateway can't be pointed anywhere else.

**4. Chart widget workaround**

This section covers the issue described in [the README](../README.md#known-issue-genie-chart-widget-in-cowork). Remove it once Databricks or Microsoft fix it.

```xml
<set-variable name="widgetCall" value="@{
  ...
  if (method != "resources/read" && method != "tools/call") { return false; }
  if (context.Request.Headers.ContainsKey("Mcp-Session-Id")) { return false; }
  ...
  return m == null || m["io.modelcontextprotocol/protocolVersion"] == null;
}" />
```

This decides whether the request is one of the chart widget's own calls. It's true only when all of these hold:
- the call loads the widget page (`resources/read`) or calls a tool (`tools/call`);
- it has no MCP session;
- it carries no protocol version in `_meta`.

Normal calls from Copilot and Cowork already carry a protocol version, so they skip the rest of this section.

```xml
<set-header name="MCP-Protocol-Version"> 2026-07-28 </set-header>
<set-header name="Mcp-Method"> the request's method </set-header>
<set-header name="Mcp-Name"> the tool name or page address </set-header>
```

Genie One requires these three headers on MCP `2026-07-28` requests. They're filled in from the request body.

```xml
<set-body>@{
  ...
  m["io.modelcontextprotocol/protocolVersion"] = "2026-07-28";
  m["io.modelcontextprotocol/clientInfo"] = { name: "copilot-widget-host" };
  m["io.modelcontextprotocol/clientCapabilities"] = { extensions: { "io.modelcontextprotocol/ui": ... } };
  ...
}</set-body>
```

This adds the missing `_meta` fields to the request body, including the MCP Apps capability that tells Genie the client can show the widget. Anything already in `_meta`, such as `progressToken`, is kept. Genie then returns the widget page and progress updates.

**5. Forward and stream**

```xml
<forward-request timeout="300" buffer-response="false" />
```

API Management forwards the call and streams the reply back as it arrives. Genie answers can take a while, so the timeout is 300 seconds. With buffering off, progress updates reach the user without waiting for the full response.

**6. A token that fails the check**

```xml
<on-error>
  <choose>
    <when condition="@(context.LastError.Source == "validate-azure-ad-token")">
      <return-response> ... 401, WWW-Authenticate: Bearer error="invalid_token" ... </return-response>
    </when>
  </choose>
</on-error>
```

An expired or wrong token gets a `401` with `error="invalid_token"`, so an MCP client signs the user in again. Like section 0, it leaves out `resource_metadata`.

## The OAuth protected resource metadata API

This small API publishes the sign-in details that MCP clients look up after the `401` ([RFC 9728](https://www.rfc-editor.org/rfc/rfc9728)). The Bicep creates it when `enableMcpClientSignIn` is `true`.

**Setup**

- Create an HTTP API with **API URL suffix** `.well-known`, no backend, and subscription required off.
- Add two `GET` operations: `/oauth-protected-resource` and `/oauth-protected-resource/*`. Clients try the second address first, with the MCP server's path after it, then the first.
- Policy: [infra/policies/oauth-protected-resource.xml](../infra/policies/oauth-protected-resource.xml)

**Policy**

```xml
<return-response>
  <set-status code="200" reason="OK" />
  <set-header name="Content-Type" exists-action="override">
    <value>application/json</value>
  </set-header>
  <set-body>{
    "resource": "https://<gateway-host>/ai-gateway/mcp-services/system.ai.genie_one_mcp",
    "authorization_servers": ["https://login.microsoftonline.com/{{entra-tenant-id}}/v2.0"],
    "scopes_supported": ["2ff814a6-3304-4ab8-85cb-cd0e6f879c1d/user_impersonation"],
    "bearer_methods_supported": ["header"]
  }</set-body>
</return-response>
```

- **`resource`** is the public URL clients call. It must match that URL exactly. API Management only sees its own hostname, so the Bicep writes in the Front Door hostname, or `publicHostname` if you use a custom domain.
- **`authorization_servers`** tells the client to sign in with your Entra tenant.
- **`scopes_supported`** tells the client to ask for an Azure Databricks token, which is what section 1 checks.
- There's no token check, because clients read this before they sign in.

## Optional: the Databricks SQL MCP server

This MCP server gives Copilot direct SQL access to the workspace. It's useful alongside Genie for data engineering questions.

**Setup**

- Create a backend `databricks-sql` with the workspace URL.
- Create an MCP server of the "existing MCP server" kind, with path `databricks-sql`, linked to that backend. Its endpoint is `https://<gateway-host>/databricks-sql/mcp`.
- Policy: [infra/policies/databricks-sql-mcp.xml](../infra/policies/databricks-sql-mcp.xml)

### Policy, section by section

1. **Check the user's token.** Same as above.
2. **Pass the same token on.** Same as above.
3. **Block the tool that runs arbitrary SQL.**

   ```xml
   <set-variable name="rpcTool" value="@{ ... tools/call ? params.name : "" }" />
   <set-variable name="rpcId" value="@{ ... the request id ... }" />
   <choose>
     <when condition="@((string)context.Variables["rpcTool"] == "execute_sql")">
       <return-response> ... MCP error: "execute_sql is disabled here..." ... </return-response>
     </when>
   </choose>
   ```

   - The first two lines read which tool is being called and the request's ID.
   - If the tool is `execute_sql`, API Management answers straight away with an MCP error, so the call never reaches Databricks. Copilot then uses `execute_sql_read_only`.
   - The reply uses status `200` with an MCP error inside it. That's the form MCP clients expect, so Copilot can explain the error and try another tool.
   - For truly read-only access, also limit what users can do in Databricks.
4. **Send the call to the SQL endpoint.**

   ```xml
   <rewrite-uri template="/api/2.0/mcp/sql" copy-unmatched-params="false" />
   ```

   The Databricks SQL MCP server lives at `/api/2.0/mcp/sql` on the workspace. This maps the gateway's MCP endpoint to that path.

## Logging

Turn on API Management diagnostics to Log Analytics or Application Insights for these servers. Log request IDs, the routing result and failures. Leave request bodies and the `Authorization` header out of routine logs, because they hold user prompts and tokens.

## Sources

- [Expose an existing MCP server in API Management](https://learn.microsoft.com/en-us/azure/api-management/expose-existing-mcp-server)
- [validate-azure-ad-token policy](https://learn.microsoft.com/en-us/azure/api-management/validate-azure-ad-token-policy)
- [set-backend-service policy](https://learn.microsoft.com/en-us/azure/api-management/set-backend-service-policy)
- [Use named values in API Management policies](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-properties)
- [Genie One MCP server](https://learn.microsoft.com/en-us/azure/databricks/agents/mcp-tools/genie-mcp)
- [MCP authorization specification](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization)
- [RFC 9728: OAuth 2.0 Protected Resource Metadata](https://www.rfc-editor.org/rfc/rfc9728)
- [Databricks managed MCP servers](https://learn.microsoft.com/en-us/azure/databricks/generative-ai/mcp/managed-mcp)
- [MCP apps plugin author guide for Cowork](https://learn.microsoft.com/en-us/copilot/cowork/mcp-apps-support)
