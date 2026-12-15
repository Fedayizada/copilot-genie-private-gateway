-- Run in the Databricks workspace (SQL editor or notebook) as a metastore admin.
-- Grants a user or group what's needed to call the Genie One MCP server.
-- Their normal Unity Catalog permissions still decide what data Genie can answer with.
-- See: https://learn.microsoft.com/en-us/azure/databricks/agents/mcp-tools/genie-mcp

-- A metastore admin first needs MANAGE on system.ai to grant access to Databricks-provided MCPs.
-- GRANT MANAGE ON SCHEMA system.ai TO `<your-admin>`;

GRANT USE CATALOG ON CATALOG system TO `genie-users`;
GRANT USE SCHEMA  ON SCHEMA  system.ai TO `genie-users`;

-- EXECUTE on the Genie One MCP service is granted with the Databricks CLI:
--   databricks grants update mcp_service system.ai.genie_one_mcp \
--     --json '{"changes":[{"principal":"genie-users","add":["EXECUTE"]}]}'
