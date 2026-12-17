# Foundry Connection & Search Knowledge Hygiene

## 1. What it does

This read-only toolkit scans an Azure subscription for Microsoft Foundry connections and Azure AI Search knowledge-base objects. It identifies unused connections, duplicate connections pointing to the same target endpoint, and leftover Search knowledge sources and generated objects that are no longer attached to any knowledge base. Every scan makes only `GET` requests and writes local Markdown, CSV, and JSON reports without modifying or deleting any Azure resource.

---

## 2. Start here

Install PowerShell 7 and `Az.Accounts`, then sign in to Azure:

```powershell
winget install --id Microsoft.PowerShell --source winget
Install-Module -Name Az.Accounts -Scope CurrentUser
Connect-AzAccount
```

Run the scan interactively (prompts for subscription and report selection when run with no parameters):

```powershell
./Invoke-FoundryHygieneScan.ps1
```

Or pass `-SubscriptionId` and `-Report` directly (never prompts when `-SubscriptionId` is provided):

**Both reports (default):**
```powershell
./Invoke-FoundryHygieneScan.ps1 -SubscriptionId 11111111-1111-1111-1111-111111111111
```

**Connections only:**
```powershell
./Invoke-FoundryHygieneScan.ps1 -SubscriptionId 11111111-1111-1111-1111-111111111111 -Report Connections
```

**Knowledge base only:**
```powershell
./Invoke-FoundryHygieneScan.ps1 -SubscriptionId 11111111-1111-1111-1111-111111111111 -Report KnowledgeBase
```

---

## 3. What you get

Each scan writes one timestamped folder under `./reports` (or `-OutputPath`). Open `scan-summary.md` first:

```text
<OutputPath>/scan-<utc>/
  scan-summary.md                         open this first
  connections/<accountName>/              inventory.json, connections.csv, summary.md
  knowledge-base/<searchServiceName>/     leftovers.json, leftovers.csv, summary.md
```

When you run only one report type (`-Report Connections` or `-Report KnowledgeBase`), only that subfolder is created and the other report type is listed as `not run (not selected)` in `scan-summary.md`.

---

## 4. How to read the results

- **Keep**: used by a current agent or toolbox, or a platform default.
- **Consolidate**: duplicates another connection to the same target. The report names the one to keep.
- **Retire**: nothing current uses it, or the connection was never completed.
- **Review**: the scan could not read enough to decide.
- **In use**: the knowledge source is attached to a knowledge base.
- **Leftover**: the knowledge source is not attached to any knowledge base. This does not prove that nothing else queries its index.

---

## 5. Permissions needed, and running against private networks

### Required Azure RBAC roles

- **Subscription / ARM inventory (`https://management.azure.com/`)**: **Reader** on the subscription or target Microsoft Foundry (`AIServices`) accounts and Azure AI Search services.
- **Foundry project data plane (`https://<account>.services.ai.azure.com`)**: **Azure AI User** (or a custom role with data-plane read access for agents and toolboxes) on each project in the account.
- **Azure AI Search data plane (`https://<service>.search.windows.net`)**: **Search Service Contributor** (or a custom role with read access to `/knowledgebases`, `/knowledgesources`, `/indexes`, `/indexers`, `/datasources`, and `/skillsets`).

### Running against private networks

When a Foundry account or Azure AI Search service disables public network access (`publicNetworkAccess: Disabled`) and uses a private endpoint, data-plane requests from outside that virtual network return `403 Forbidden`. Run the scan from a machine, jump box, or self-hosted runner inside that private network with private DNS resolution for `*.privatelink.services.ai.azure.com`, `*.privatelink.cognitiveservices.azure.com`, and `*.privatelink.search.windows.net`.

### When a project cannot be read

When a project fails during connection collection, the report records what was observed under one of four failure kinds (and marks that project's connections as `Review` without blocking other projects):

- **`http`**: The Azure or Foundry endpoint returned an HTTP error response (for example `403 Forbidden` or `404 Not Found`), including the step in flight, status code, reason phrase, and service message. A private-access hint is appended only when the response was `403` and the account has `publicNetworkAccess: Disabled`.
- **`network`**: No HTTP response was received from the endpoint (for example DNS resolution failure, timeout, or TLS error).
- **`token`**: `Get-AzAccessToken` failed to acquire an access token for the target resource (`https://management.azure.com/` or `https://ai.azure.com/`).
- **`script`**: An unexpected error occurred inside the PowerShell script while processing project data (not an Azure API error).

Row reasons in `connections.csv`, warnings in `summary.md`, and entries in `scan-summary.md` truncate long messages to 300 characters plus `…`. To read the complete untruncated message along with `project`, `step`, `kind`, `status`, and `url` (without query parameters), open the `failures` array in `connections/<accountName>/inventory.json`.

---

## 6. Running one report on its own

You can run the subscription scan or either report script directly. Standalone runs write to `<OutputPath>/connections/<accountName>-<utc>/` or `<OutputPath>/knowledge-base/<searchServiceName>-<utc>/` unless `-ReportFolder` is specified.

### `Invoke-FoundryHygieneScan.ps1`

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `-SubscriptionId` | No | Interactive prompt | Azure subscription ID to scan. When omitted, lists visible subscriptions and prompts if more than one exists. |
| `-OutputPath` | No | `./reports` | Parent directory where `scan-<utc>` is created. |
| `-ConnectionLimit` | No | `120` | Connection limit setting passed to `Get-FoundryConnectionInventory.ps1` (defaults to `120`). |
| `-Report` | No | `Connections, KnowledgeBase` | Report types to run (`Connections`, `KnowledgeBase`, or both). |

### `Get-FoundryConnectionInventory.ps1`

```powershell
./Get-FoundryConnectionInventory.ps1 `
  -SubscriptionId 11111111-1111-1111-1111-111111111111 `
  -ResourceGroup  rg-contoso-ai `
  -AccountName    contoso-foundry-prod
```

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `-SubscriptionId` | Yes | — | Azure subscription ID containing the Foundry account. |
| `-ResourceGroup` | Yes | — | Resource group name containing the Foundry account. |
| `-AccountName` | Yes | — | Microsoft Foundry (`AIServices`) account name. |
| `-OutputPath` | No | `./reports` | Parent directory where `connections/<accountName>-<utc>` is created when `-ReportFolder` is not set. |
| `-ReportFolder` | No | — | Exact folder path where `inventory.json`, `connections.csv`, and `summary.md` are written. |
| `-ConnectionLimit` | No | `120` | Connection limit setting used to calculate account headroom (defaults to `120`). |
| `-IncludeHistoricalVersions` | No | `$false` | Also inspect non-latest agent versions and unreferenced non-latest toolbox versions into `references.stale`. |
| `-DryRun` | No | `$false` | Print the `GET` endpoints that would be called and exit without calling Azure. |

### `Get-SearchKnowledgeLeftovers.ps1`

```powershell
./Get-SearchKnowledgeLeftovers.ps1 -SearchServiceName contoso-search-prod
```

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `-SearchServiceName` | Yes | — | Azure AI Search service name (`https://<name>.search.windows.net`). |
| `-OutputPath` | No | `./reports` | Parent directory where `knowledge-base/<searchServiceName>-<utc>` is created when `-ReportFolder` is not set. |
| `-ReportFolder` | No | — | Exact folder path where `leftovers.json`, `leftovers.csv`, and `summary.md` are written. |
| `-ApiVersion` | No | `2026-04-01` | Azure AI Search data-plane REST API version. |
| `-DryRun` | No | `$false` | Print the `GET` endpoints that would be called and exit without calling Azure. |

---

## 7. Limits

- **Tested scope:** Verified against Microsoft Foundry `AIServices` accounts (`api-version=2025-06-01` for ARM connections/projects and `api-version=v1` for prompt agents and toolboxes) and Azure AI Search services (`api-version=2026-04-01` for knowledge bases, knowledge sources, indexes, indexers, data sources, and skillsets).
- **Connection limit setting:** The connection limit is a setting that defaults to `120` (`-ConnectionLimit 120`) and is evaluated per Foundry account, never summed across accounts.
- **What the reports cannot tell you:**
  - Azure APIs do not expose a last-used timestamp for connections or Search indexes, nor do they log which application or caller queried a Search index.
  - Connections used only by external application code, SDK clients, evaluations, or non-prompt agents/skills are not visible to prompt-agent and toolbox inspection.
  - A `Leftover` knowledge source means no knowledge base on that Search service references it; it does not prove that nothing else queries its index directly.
  - How a finding is approved for cleanup is left to each organization.


