# Multi-Tenant SaaS Application

## Overview
A reference architecture for a multi-tenant SaaS application on Azure with complete tenant isolation, config-driven onboarding, per-tenant SQL Elastic Pool databases, and Azure AD B2C for authentication.

## Tenancy Model: Database Per Tenant
Each tenant gets its own Azure SQL database within an Elastic Pool — full data isolation with cost efficiency.

```
[Azure AD B2C]  ←  All tenants authenticate here
       │
       ▼
[Azure API Management]  ←  Tenant identified from JWT claim
       │
       ▼
[App Service]
  TenantMiddleware.cs resolves tenant from:
    1. JWT 'tenant_id' claim
    2. Subdomain: acme.yourapp.com
    3. API key header
       │
       ├──▶ TenantA database (SQL Elastic Pool)
       ├──▶ TenantB database (SQL Elastic Pool)
       └──▶ TenantC database (SQL Elastic Pool)
```

## Azure Services
| Service | Purpose |
|---------|---------|
| Azure AD B2C | Multi-tenant identity, custom policies |
| Azure SQL Elastic Pool | Database-per-tenant with shared compute |
| Azure App Service | Application hosting (single deployment) |
| Azure API Management | Tenant routing, rate limiting |
| Azure Key Vault | Per-tenant connection string secrets |
| Redis Cache | Per-tenant caching layer |

## Tenant Onboarding Flow
```
Admin creates new tenant
  → Insert into Tenants table (master DB)
  → Create new SQL DB in Elastic Pool
  → Run schema migration on new tenant DB
  → Create Azure AD B2C tenant group
  → Store connection string in Key Vault
  → Send welcome email to tenant admin
```

## Folder Structure
```
08-multi-tenant-saas-app/
├── bicep/
│   ├── main.bicep
│   └── modules/
│       ├── elasticpool.bicep
│       ├── adb2c.bicep
│       └── keyvault-secrets.bicep
├── src/
│   ├── Api/
│   │   ├── Middleware/TenantMiddleware.cs
│   │   ├── Services/TenantResolver.cs
│   │   └── Services/TenantProvisioningService.cs
│   └── Database/
│       ├── MasterDb/                # Tenant registry schema
│       └── TenantDb/                # Per-tenant schema migrations
└── docs/
    ├── tenant-isolation.md
    └── onboarding-guide.md
```

## Tenant Resolution (C#)
```csharp
public class TenantMiddleware
{
    public async Task InvokeAsync(HttpContext context)
    {
        // 1. Try subdomain
        var host = context.Request.Host.Host;
        var subdomain = host.Split('.')[0];

        // 2. Try JWT claim
        var tenantId = context.User.FindFirst("tenant_id")?.Value;

        // 3. Resolve connection string from Key Vault
        var connStr = await _keyVault.GetSecretAsync($"tenant-{tenantId}-connstr");
        context.Items["TenantConnectionString"] = connStr.Value;

        await _next(context);
    }
}
```

## License
MIT
