# Microsoft Foundry Toolbox & Connection Best Practices

**Customer Engineering & Architecture Guide — Scaling Multi-Project Agent Platforms Without Hitting Connection Ceilings**

---

## Executive Summary

As Microsoft Foundry adoption grows across multiple projects and engineering teams, two operational challenges commonly surface:

1. **Account-Level Connection Exhaustion (~120–128 Connections):** When developers attach knowledge bases (Foundry IQ / Azure AI Search) or Model Context Protocol (MCP) servers directly to individual agents in the Foundry portal, the default workflow creates a **new project-level connection per agent attachment**—even when pointing at the exact same backend service. Connection counts scale with $\text{projects} \times \text{agents} \times \text{tools}$ rather than with distinct backend endpoints.
2. **Orphaned Azure AI Search Knowledge Artifacts:** Deleting a knowledge base in Foundry does not automatically delete the underlying Azure AI Search vector index, indexer, skillset, data source, or staging blob container unless the **knowledge source** itself is removed.

This guide provides a complete engineering and governance playbook to:
- **Reclaim immediate connection headroom** using the read-only **Foundry Hygiene Scan** (`Invoke-FoundryHygieneScan.ps1`).
- **Prevent future connection sprawl** by consolidating shared tools into **Microsoft Foundry Toolboxes (Preview)** behind a single MCP-compatible endpoint.
- **Enforce least-privilege security and capture real `LastUsed` tool telemetry** by routing MCP and Toolbox traffic through **AI Gateway / Azure API Management (APIM)**.

---

## Table of Contents

1. [Part 1: Understanding the Connection Ceiling & Sprawl](#part-1-understanding-the-connection-ceiling--sprawl)
2. [Part 2: Microsoft Foundry Toolboxes — Build, Discover, Consume, Govern](#part-2-microsoft-foundry-toolboxes--build-discover-consume-govern)
3. [Part 3: Security, Authentication & AI Gateway Governance](#part-3-security-authentication--ai-gateway-governance)
4. [Part 4: Day-2 Operational Playbook — Running the Read-Only Hygiene Scan](#part-4-day-2-operational-playbook--running-the-read-only-hygiene-scan)
5. [Part 5: Target Operating Model & IaC Templates](#part-5-target-operating-model--iac-templates)

---

## Part 1: Understanding the Connection Ceiling & Sprawl

### 1.1 Why Connections Multiply Across Projects

In Microsoft Foundry, connections are Azure Resource Manager (ARM) child resources that store target endpoints, authentication mode, and credentials:

- **Account-level connections:** `Microsoft.CognitiveServices/accounts/{account}/connections/{name}`
- **Project-level connections:** `Microsoft.CognitiveServices/accounts/{account}/projects/{project}/connections/{name}`

When teams wire up tools per agent without a shared connection strategy:

| Pattern | How Connections Are Created | Impact on a 24-Project Account |
|---|---|---|
| **Ad-Hoc Per-Agent Wiring (Anti-Pattern)** | Every time a knowledge base or MCP tool is added to an agent in the portal, a new project connection (`search-conn-01`, `search-conn-02`, `mcp-workiq-03`) is created for the same backend URI. | Quickly reaches **120+ connections**, blocking new tool or knowledge base creation across the account. |
| **Shared Connections + Foundry Toolboxes (Recommended)** | One shared connection per distinct backend target, with domain tools grouped into curated **Foundry Toolboxes**. | Typically requires **fewer than 15 connections** across the entire Foundry account, regardless of agent count. |

> **Documentation Note on the Connection Limit:** Microsoft Learn's *Foundry Models quotas and limits* page documents limits for resources per region (100), projects per resource (250), and deployments per resource (32), while the *Agent Service limits* page documents tool-registration limits per agent. Neither page currently publishes the account-level connection ceiling (~120–128 observed in production). Treat **120** as your default operational threshold (`-ConnectionLimit 120` in the hygiene scan) and open an Azure Support request if you need product-group confirmation on ceiling increases for a specific region or subscription.

---

### 1.2 Account Scope vs. Project Scope, `isDefault`, and the Missing `lastUsed` Signal

Three questions frequently arise when auditing existing Foundry connections:

#### Question 1: How do Account-level and Project-level connections differ?
- **Account-level (`Scope = account`):** Created on the parent Foundry account. When `isSharedToAll: true` is set, the connection is automatically visible to all projects in that account. Use this for enterprise-wide shared backends (shared Azure AI Search, shared APIM MCP gateway, shared Application Insights).
- **Project-level (`Scope = project`):** Created inside a single project (`projects/{project}/connections`). Only agents and toolboxes in that project can reference it, **but it still counts toward the parent account's connection ceiling**.

#### Question 2: What does `isDefault: true` mean—especially on manually added tools like Work IQ or Azure MCP?
In the Foundry data-plane and ARM APIs, `isDefault: true` has two distinct meanings depending on connection category:

1. **Core Backing Service Categories (`AzureOpenAI`, `AIServices`, `CognitiveSearch`, `AzureStorageAccount`, `AzureBlob`, `AppInsights`):**
   Marks the platform-provisioned default backing resource wired when the Foundry account or project was created. These should be kept (`Keep`).
2. **Custom / MCP Tool Connections (`CustomKeys`, `RemoteTool`, `ApiKey`):**
   When an engineer manually registers a tool connection in the portal (such as **Work IQ** or **Azure MCP**), Foundry can mark that connection `isDefault: true` simply to indicate it is the project's default connection *for that connector type*.
   - **Important:** `isDefault: true` **does not grant license entitlement, RBAC permissions, or network access**, and it **does not mean an agent is actively using it**.
   - If your project does not have entitlement or access to use that tool (for example, an unentitled Work IQ connection) or no current agent/toolbox references it, it is safe to remove (`Retire`).

#### Question 3: Can we get a `lastUsed` timestamp from the Foundry Connection API?
- **No.** Neither the ARM Connection resource (`2025-06-01`) nor the Foundry data-plane `/connections` API records a `lastUsed` timestamp or invocation counter.
- **How to determine active use today:** The read-only hygiene scan deterministically inspects live **Prompt Agents**, **Hosted Agents**, **Foundry Toolboxes** (both `default_version` and historical versions), and **AI Search Knowledge Bases** to see which connections are actively referenced.
- **How to capture true runtime `LastUsed` timestamps going forward:** Route MCP and Toolbox endpoints through **AI Gateway / Azure API Management (APIM)** with Application Insights / Log Analytics diagnostics enabled (see [Section 3.2](#32-centralized-mcp-governance--lastused-telemetry-with-ai-gateway--apim)).

---

## Part 2: Microsoft Foundry Toolboxes — Build, Discover, Consume, Govern

### 2.1 What Is a Foundry Toolbox?

A **Foundry Toolbox (Preview)** is a project-level resource in Microsoft Foundry that groups related tools into a single, versioned, governed collection and exposes them through **one MCP-compatible endpoint**:

```text
https://<foundry-resource>.services.ai.azure.com/api/projects/<project-name>/toolboxes/<toolbox-name>/mcp?api-version=v1
```

Instead of wiring $N$ tools to $M$ agents individually, platform and domain teams follow four lifecycle pillars:

1. **Build:** Group related MCP servers, Foundry IQ (Azure AI Search) knowledge bases, OpenAPI specs, Agent-to-Agent (A2A) endpoints, Web Search, File Search, Code Interpreter, and Skills into a domain Toolbox using shared connections.
2. **Discover:** Developers browse curated Toolboxes in the project catalog—complete with descriptions, organizational instructions, and version history—rather than creating duplicate connections.
3. **Consume:** Toolboxes are **Foundry-homed, not Foundry-bound**. Any MCP-compatible runtime can consume a Toolbox endpoint:
   - **Foundry Agent Service** (Prompt Agents & Workflow Agents)
   - **Microsoft Agent Framework**, **LangGraph**, or custom code-first orchestrators
   - **GitHub Copilot** and **VS Code MCP** clients
4. **Govern:** Administrators manage credentials, version promotion (`default_version`), and AI Gateway policies in one place.

```
+-----------------------------------------------------------------------------------+
|                        MICROSOFT FOUNDRY TOOLBOX (PREVIEW)                        |
|                                                                                   |
|  +-----------------------+    +------------------------------------------------+  |
|  | Shared Connections &  |    | Curated Domain Toolbox                         |  |
|  | Capabilities          |    |  /toolboxes/<toolbox-name>/mcp?api-version=v1  |  |
|  | - MCP Servers         |--->|                                                |  |
|  | - Foundry IQ (Search) |    |  - Versioned (v1, v2, v3 [default_version])    |  |
|  | - OpenAPI & A2A       |    |  - Tool Search (tool_search + call_tool)       |  |
|  | - Web/File/Code Int.  |    |  - Attached Skills & Organization Context      |  |
|  +-----------------------+    +-----------------------+------------------------+  |
+-------------------------------------------------------|---------------------------+
                                                        |
                  +-------------------------------------+-------------------------------------+
                  |                                     |                                     |
                  v                                     v                                     v
   +------------------------------+      +------------------------------+      +------------------------------+
   | Foundry Agent Service        |      | Agent Framework / LangGraph  |      | GitHub Copilot / VS Code     |
   | (Prompt & Workflow Agents)   |      | (External MCP Clients)       |      | (IDE Developer Workflows)    |
   +------------------------------+      +------------------------------+      +------------------------------+
```

---

### 2.2 Toolbox Versioning: Consumer Endpoint vs. Immutable Version Endpoint

Every edit to a Foundry Toolbox creates a **new immutable version** (`v1`, `v2`, `v3`) rather than overwriting the existing definition in place. Foundry exposes two endpoint patterns for every Toolbox:

| Endpoint Type | URL Pattern | Behavior & When to Use |
|---|---|---|
| **Consumer Endpoint (Recommended Default)** | `.../ projects/<project>/toolboxes/<name>/mcp?api-version=v1` | Automatically resolves to whichever version is currently set as `default_version` on the Toolbox. Promoting `v3` to `default_version` updates all connected agents with **zero agent redeployments**. |
| **Immutable Version Endpoint (Staging / Pinned)** | `.../projects/<project>/toolboxes/<name>/versions/<ver>/mcp?api-version=v1` | Always resolves to a specific frozen version (`<ver>`). Use for canary/staging validation before promoting a version, or for regulated workflows that require strict change control. |

> **Governance Watchout — Version Drift:** If an engineer edits a Toolbox (creating `v3` with a new connection) but does not promote `v3` to `default_version`, or if an older version (`v1`) still references a legacy connection, the hygiene scan marks that connection as `Keep (non-default toolbox version)` so you can either promote the new version or clean up obsolete toolbox versions before retiring the connection.

---

### 2.3 Scaling Past 100 Tools: `tool_search`, `call_tool`, and `Skills`

When consolidating tools into shared Toolboxes, exposing dozens or hundreds of tool schemas in a single prompt can inflate token usage and degrade tool-selection accuracy. Foundry Toolboxes address this with two features:

#### 1. Tool Search (`tool_search` + `call_tool`)
- When **Tool Search** is enabled on a Toolbox, the agent is given only two lightweight meta-tools up front: `tool_search` and `call_tool`.
- At runtime, the agent queries `tool_search` with its task intent, loads **only the 2–3 relevant tool schemas** into the context window, and executes them via `call_tool`.
- **Pinned Tools:** Mark high-frequency core tools as **Pinned** so their schemas are always loaded without a search step.
- **Auto-Pinned Tools:** Built-in grounding tools (such as Foundry IQ knowledge bases and Web Search) are auto-pinned automatically.
- **Organization Context:** Add domain-specific terminology and routing hints on the Toolbox so `tool_search` ranks internal tools accurately.

#### 2. Skills (Preview) — Pairing *What* with *How*
- **Tools** define *what* an agent can call (APIs, databases, search indexes).
- **Skills** are immutable, versioned instruction packages attached to a Toolbox that define *how* the agent should combine those tools to complete a repeatable operational procedure (including step order, validation rules, and fallback behavior).

```json
{
  "name": "manufacturing-ops-toolbox",
  "description": "Governed MCP + Foundry IQ toolbox with Tool Search and Skills",
  "default_version": "3",
  "tool_search": {
    "enabled": true,
    "organization_context": "Use plant-telemetry-mcp for live line metrics and sop-knowledge-base for maintenance procedures.",
    "pinned_tools": [
      "get_line_status",
      "query_active_alerts"
    ]
  },
  "skills": [
    {
      "name": "shift-handover-triage",
      "version": "1.2.0",
      "description": "Standardized 4-step workflow for correlating line alerts with maintenance SOPs"
    }
  ]
}
```

---

### 2.4 Supported Tools Matrix: Toolbox vs. Direct Agent Integration

Use this Microsoft Learn decision matrix to decide whether a capability belongs inside a shared **Foundry Toolbox** or wired via **Direct Agent Integration**:

| Tool / Capability | Direct Agent Integration | Foundry Toolbox (Preview) | Recommended Pattern |
|---|:---:|:---:|---|
| **Model Context Protocol (MCP)** | Yes | **Yes (Primary Candidate)** | **Consolidate into Toolbox** using a single shared connection per MCP server or APIM route. |
| **Foundry IQ (Azure AI Search KB)** | Yes | **Yes (Primary Candidate)** | **Consolidate into Toolbox** so multiple agents share one Search connection and knowledge base. |
| **OpenAPI Tools** | Yes | **Yes (Primary Candidate)** | **Group domain REST APIs into a Toolbox** with shared auth credentials. |
| **Agent-to-Agent (A2A)** | Yes | **Yes (Primary Candidate)** | **Register specialist A2A endpoints in a Toolbox** for multi-agent discovery. |
| **Work IQ & Fabric IQ** | Yes | **Yes (When Entitled)** | **Include in Toolbox only when the project has verified M365 / Fabric license & RBAC access.** |
| **Web Search, File Search, Code Interpreter** | Yes | **Yes** | Bundle alongside domain tools when agents share the same grounding/sandbox policy. |
| **Tool Search & Skills (Preview)** | — | **Yes (Toolbox Native)** | Enable `tool_search` for large catalogs (100+ tools) and attach versioned `Skills`. |
| **Function Calling (Local SDK Functions)** | **Yes** | No (Direct Only) | Keep in-process application callbacks wired directly on the agent. |
| **Grounding with Bing / Computer Use / SharePoint / Azure Functions** | **Yes** | No (Direct Only) | Configure directly on the specific agents that require these specialized capabilities. |

---

## Part 3: Security, Authentication & AI Gateway Governance

### 3.1 Six Non-Negotiable Rules for Secure MCP & Tool Connections

When connecting agents to MCP servers or Toolboxes, enforce these six controls from Microsoft Learn's MCP security guidance:

1. **Always specify a non-empty `allowed_tools` list (`allowed_tools: []` allows ALL tools!):**
   > **Critical Trap:** In Foundry Agent Service, omitting `allowed_tools` or setting `allowed_tools: []` (an empty array) means **every tool exposed by the MCP server or Toolbox is allowed**—not zero tools. Always pass an explicit, non-empty list of permitted tool names for each agent.
2. **Require human approval for state-changing tools (`require_approval: "always"`):**
   Keep `require_approval: "never"` only for strictly idempotent, read-only lookup tools. Require approval (`"always"`) for any tool that creates, updates, deletes, or sends external messages.
3. **Select the right authentication model for each backend:**
   - **Managed Identity (`AAD`):** Default choice for Azure-hosted services (Azure AI Search, Azure Storage, APIM-fronted internal MCP servers). Zero secret rotation overhead.
   - **OAuth On-Behalf-Of (OBO):** Use when downstream tools must enforce per-user access control lists (M365, SharePoint, user-scoped enterprise APIs).
   - **Key-based (`CustomKeys` / `ApiKey`):** Use only for third-party endpoints that do not support Entra ID, and inject keys via Azure Key Vault / APIM named values rather than duplicating raw keys across project connections.
4. **Defend against indirect prompt injection:**
   Treat all data returned by search indexes, tickets, emails, and MCP tools as untrusted input. Isolate high-privilege write tools from agents that ingest untrusted external text.
5. **Verify project entitlement even on `isDefault: true` connections:**
   Audit every connection's actual RBAC and license entitlement per project. Remove connections (such as unentitled Work IQ registrations) that projects cannot legally or technically invoke.
6. **Connect only to trusted, gateway-fronted MCP endpoints:**
   Never point production agents at unverified public MCP URLs or raw developer tunnels.

#### Reference Agent Configuration: Least-Privilege MCP Binding

```json
{
  "name": "plant-maintenance-assistant",
  "model": "gpt-4.1",
  "tools": [
    {
      "type": "mcp",
      "server_label": "manufacturing-ops-toolbox",
      "server_url": "https://<foundry-resource>.services.ai.azure.com/api/projects/<project>/toolboxes/manufacturing-ops-toolbox/mcp?api-version=v1",
      "require_approval": "never",
      "allowed_tools": [
        "get_line_status",
        "query_active_alerts",
        "search_maintenance_sops"
      ]
    },
    {
      "type": "mcp",
      "server_label": "workorder-write-mcp",
      "server_url": "https://<apim-gateway>.azure-api.net/mcp/workorders",
      "require_approval": "always",
      "allowed_tools": [
        "create_maintenance_ticket"
      ]
    }
  ]
}
```

---

### 3.2 Centralized MCP Governance & `LastUsed` Telemetry with AI Gateway / APIM

Because Foundry's Connection API does not track runtime tool usage or `lastUsed` timestamps, Microsoft Learn recommends placing **AI Gateway / Azure API Management (APIM)** in front of MCP servers and Toolboxes.

#### Critical Ordering Rule
1. **Register the MCP server or route in AI Gateway / APIM first.**
2. **Configure the Foundry connection or Toolbox to use the gateway-routed URL** (`https://<gateway-host>/<mcp-route>`).
   > **Warning:** Governance policies, authentication checks, rate limits, and usage logging apply **only** to traffic sent through the gateway-routed URL. If an agent connects directly to the backend MCP server URL, gateway governance is completely bypassed.

```
+------------------------+       HTTPS (Gateway-Routed URL)       +-----------------------------------+
| Foundry Agents &       | -------------------------------------> | AI Gateway / Azure API Management |
| Toolboxes              |   https://<gateway-host>/<mcp-route>   | - validate-azure-ad-token (Entra) |
+------------------------+                                        | - rate-limit-by-key (per project) |
                                                                  | - Key Vault named-value injection |
                                                                  | - Emit MCP Tool Name & Project ID |
                                                                  +-----------------+-----------------+
                                                                                    |
                                                       +----------------------------+----------------------------+
                                                       |                                                         |
                                                       v                                                         v
                                        +------------------------------+                          +------------------------------+
                                        | Backend MCP Servers & APIs   |                          | Log Analytics / App Insights |
                                        | (Private VNet / App Service) |                          | (True LastUsed & Call Count) |
                                        +------------------------------+                          +------------------------------+
```

#### Sample APIM Inbound Policy for MCP Governance & Telemetry

```xml
<policies>
  <inbound>
    <base />
    <!-- 1. Enforce Entra ID token validation from Foundry Managed Identity or OBO -->
    <validate-azure-ad-token tenant-id="{{entra-tenant-id}}" failed-validation-httpcode="401">
      <audiences>
        <audience>https://ai.azure.com</audience>
      </audiences>
    </validate-azure-ad-token>

    <!-- 2. Rate-limit tool calls per Foundry project header -->
    <rate-limit-by-key calls="120" renewal-period="60"
                       counter-key="@(context.Request.Headers.GetValueOrDefault("x-ms-foundry-project", "unknown"))" />

    <!-- 3. Inject backend credential from Key Vault Named Value -->
    <set-header name="Authorization" exists-action="override">
      <value>@("Bearer " + "{{mcp-backend-secret}}")</value>
    </set-header>

    <!-- 4. Emit tool invocation telemetry for LastUsed tracking -->
    <trace source="foundry-mcp-governance" severity="information">
      <message>@{
        var body = context.Request.Body?.As<JObject>(preserveContent: true);
        var toolName = body?["params"]?["name"]?.ToString() ?? "mcp-discovery";
        var project = context.Request.Headers.GetValueOrDefault("x-ms-foundry-project", "unknown");
        return $"project={project};tool={toolName};method={body?["method"]}";
      }</message>
    </trace>
  </inbound>
</policies>
```

#### KQL Query: Actual Tool Usage Count & `LastUsed` Timestamp (Log Analytics)

Once APIM diagnostics are wired to Log Analytics, run this KQL query to see exact invocation counts and the last time each MCP route or tool was used:

```kql
ApiManagementGatewayLogs
| where TimeGenerated > ago(30d)
| where BackendId startswith "mcp-" or OperationId contains "mcp"
| extend FoundryProject = tostring(RequestHeaders["x-ms-foundry-project"])
| summarize
    TotalCalls  = count(),
    SuccessRate = round(100.0 * countif(ResponseCode < 400) / count(), 1),
    LastUsedUtc = max(TimeGenerated)
  by BackendId, OperationId, FoundryProject
| order by LastUsedUtc desc
```

---

## Part 4: Day-2 Operational Playbook — Running the Read-Only Hygiene Scan

### 4.1 Prerequisites & Quickstart Commands

The **Foundry Connection & Knowledge Base Hygiene Toolkit** (`Invoke-FoundryHygieneScan.ps1`) is 100% read-only (it issues only `GET` requests and never modifies or deletes resources).

1. **Install PowerShell 7+** and the **Az.Accounts** module:
   ```powershell
   Install-Module Az.Accounts -Scope CurrentUser
   ```
2. **Sign in to Azure:**
   ```powershell
   Connect-AzAccount
   ```
3. **Run the scan:**
   ```powershell
   # Interactive guided run (prompts for subscription and report type)
   ./Invoke-FoundryHygieneScan.ps1

   # Non-interactive run across both Connections and Knowledge Bases
   ./Invoke-FoundryHygieneScan.ps1 -SubscriptionId "<sub-guid>"

   # Run only the Foundry Connections report (custom limit 120)
   ./Invoke-FoundryHygieneScan.ps1 -SubscriptionId "<sub-guid>" -Report Connections -ConnectionLimit 120

   # Run only the Azure AI Search Knowledge Base leftovers report
   ./Invoke-FoundryHygieneScan.ps1 -SubscriptionId "<sub-guid>" -Report KnowledgeBase
   ```

---

### 4.2 Report Folder Layout

Each scan creates one timestamped folder under `reports/` (or your custom `-OutputPath`):

```text
reports/scan-20261130T180000Z/
  scan-summary.md                                  <-- Open this file first
  connections/<accountName>/
    summary.md                                     <-- Per-account connection report
    connections.csv                                <-- Full spreadsheet for filtering
    inventory.json                                 <-- Raw structured audit data
  knowledge-base/<searchServiceName>/
    summary.md                                     <-- Per-search-service KB report
    leftovers.csv                                  <-- Orphaned knowledge sources & objects
    leftovers.json                                 <-- Raw structured audit data
```

- `scan-summary.md` displays **each Foundry account on its own line** (`<now> now (limit 120), <after> after cleanup`). Counts are never summed across accounts because the connection ceiling is enforced per Foundry account.

---

### 4.3 How the Scan Classifies Every Resource

| Classification | Resource Type | Meaning | Recommended Action in Report |
|---|---|---|---|
| **Keep** | Connection | Used by a current prompt agent or toolbox (`default_version` or historical version), or is a healthy platform default backing service. | `Keep` (or `Keep (non-default toolbox version)` if only referenced by an older/unpromoted toolbox version). |
| **Consolidate** | Connection | Duplicates another connection pointing to the same normalized backend (`Category\|NormalizedTarget`). The scan elects one canonical `<survivor>` (preferring account-scoped shared connections, then highest active consumer count, then oldest creation date). | `Repoint consumers to <survivor>, confirm nothing else uses this connection, then delete it.` |
| **Retire** | Connection | No current agent or toolbox references it, or its portal setup was never completed (`missingTarget`, placeholder target, or `unconfiguredCustomKeys`). | `Confirm it is no longer needed, then delete the connection.` |
| **Review** | Connection | The project contains hosted agents (whose container code cannot be inspected via REST) or an API call returned an error. | `Review manually: ...` |
| **InUse** | AI Search Knowledge Source | Attached to at least one knowledge base on the AI Search service. | `Keep` |
| **Leftover** | AI Search Knowledge Source | Not attached to any knowledge base on the AI Search service (lists generated index, indexer, skillset, and blob container). | `Confirm it is no longer needed, then delete the knowledge source. Its generated objects are removed with it.` |

---

### 4.4 Four-Step Remediation Playbook

1. **Step 1 — Open `scan-summary.md` and check account headroom:**
   Identify any Foundry account approaching `120` connections and open its `connections/<accountName>/summary.md` and `connections.csv`.
2. **Step 2 — Repoint `Consolidate` rows to the canonical survivor (or a shared Toolbox):**
   Filter `connections.csv` to `classification == Consolidate`. Update agents to use the named `<survivor>` connection (or bundle those tools into a shared Foundry Toolbox), then delete the duplicate connection.
3. **Step 3 — Clean up `Retire` connections and `Leftover` knowledge sources:**
   - Filter `connections.csv` to `classification == Retire` (including unused manual connections or unentitled tools like Work IQ), confirm with the project owner that nothing external uses them, and delete the connections.
   - Open `knowledge-base/<searchServiceName>/leftovers.csv`, confirm each `Leftover` knowledge source is no longer queried directly by external apps, and delete the **knowledge source** in Foundry / AI Search so its generated index, indexer, and skillset are removed cleanly.
4. **Step 4 — Re-run `./Invoke-FoundryHygieneScan.ps1` to verify:**
   Confirm the updated connection count matches the projected post-cleanup headroom.

---

## Part 5: Target Operating Model & IaC Templates

### 5.1 Five-Stage Maturity Roadmap

| Stage | Focus | Key Engineering Actions |
|---|---|---|
| **Stage 1: Audit** | Baseline visibility | Run `Invoke-FoundryHygieneScan.ps1` across subscriptions to inventory connections against the 120 ceiling and identify leftover AI Search knowledge sources. |
| **Stage 2: Consolidate** | Reclaim 60–75% headroom | Repoint duplicate `Consolidate` connections to canonical survivors and remove `Retire` connections and `Leftover` knowledge sources. |
| **Stage 3: Curate Toolboxes** | Prevent per-agent duplication | Package shared MCP servers, Foundry IQ knowledge bases, OpenAPI specs, and Skills into domain **Foundry Toolboxes** consumed via `/toolboxes/<name>/mcp?api-version=v1`. |
| **Stage 4: Gate via AI Gateway / APIM** | Centralized security & `LastUsed` telemetry | Register MCP routes in AI Gateway / APIM first, point Foundry connections at `https://<gateway-host>/<mcp-route>`, and track per-tool `LastUsed` via KQL. |
| **Stage 5: Enforce in IaC & RBAC** | Continuous governance | Provision account-level shared connections (`isSharedToAll: true`) and Toolboxes via Bicep/Terraform, and restrict ad-hoc connection creation in production projects. |

---

### 5.2 Reference Bicep Template: Shared Account-Level Connections

Provisioning shared connections at the **Foundry Account level** with `isSharedToAll: true` and **Managed Identity (`AAD`)** ensures every project inherits the same connection without multiplying project-level resources:

```bicep
@description('Name of the existing Microsoft Foundry account')
param foundryAccountName string

@description('Resource ID of the shared Azure AI Search service')
param searchServiceResourceId string

@description('Endpoint of the shared Azure AI Search service')
param searchServiceEndpoint string

@description('Gateway-routed APIM URL for governed enterprise MCP servers')
param apimMcpGatewayUrl string

resource foundryAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: foundryAccountName
}

// 1. Shared Azure AI Search connection using Managed Identity (AAD)
resource sharedSearchConnection 'Microsoft.CognitiveServices/accounts/connections@2025-06-01' = {
  parent: foundryAccount
  name: 'shared-enterprise-aisearch'
  properties: {
    category: 'CognitiveSearch'
    target: searchServiceEndpoint
    authType: 'AAD'
    isSharedToAll: true
    metadata: {
      ApiType: 'Azure'
      ResourceId: searchServiceResourceId
    }
  }
}

// 2. Shared AI Gateway / APIM MCP connection shared across all projects
resource sharedMcpGatewayConnection 'Microsoft.CognitiveServices/accounts/connections@2025-06-01' = {
  parent: foundryAccount
  name: 'shared-apim-mcp-gateway'
  properties: {
    category: 'RemoteTool'
    target: apimMcpGatewayUrl
    authType: 'AAD'
    isSharedToAll: true
  }
}
```

---

## Official Microsoft Learn References

- [Create and use toolboxes in Microsoft Foundry (Preview)](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/toolboxes)
- [Discover and govern tools in Microsoft Foundry](https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/tool-catalog)
- [Best practices for using tools in Microsoft Foundry Agent Service](https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/tool-best-practices)
- [Connect to Model Context Protocol (MCP) servers (Preview)](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/model-context-protocol)
- [Authentication and security for MCP tools in Foundry](https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/mcp-authentication)
- [Foundry Models quotas and limits](https://learn.microsoft.com/en-us/azure/foundry/foundry-models/quotas-limits)
