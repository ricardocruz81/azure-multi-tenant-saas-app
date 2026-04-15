// TenantMiddleware.cs
// Resolves the current tenant from JWT claim, subdomain, or API key header
// Fetches the tenant's connection string from Azure Key Vault

using Azure.Security.KeyVault.Secrets;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Caching.Memory;

namespace SaaSApp.Api.Middleware;

public class TenantMiddleware
{
    private readonly RequestDelegate _next;
    private readonly IMemoryCache    _cache;
    private readonly SecretClient    _kvClient;

    public TenantMiddleware(RequestDelegate next, IMemoryCache cache, SecretClient kvClient)
    {
        _next     = next;
        _cache    = cache;
        _kvClient = kvClient;
    }

    public async Task InvokeAsync(HttpContext context)
    {
        var tenantId = ResolveTenantId(context);

        if (string.IsNullOrEmpty(tenantId))
        {
            context.Response.StatusCode = 400;
            await context.Response.WriteAsJsonAsync(new { error = "Unable to determine tenant. Provide a valid JWT or subdomain." });
            return;
        }

        // Fetch connection string from Key Vault (with cache to avoid repeated calls)
        var cacheKey = $"tenant-connstr-{tenantId}";
        if (!_cache.TryGetValue(cacheKey, out string? connStr))
        {
            try
            {
                var secret = await _kvClient.GetSecretAsync($"tenant-{tenantId}-connstr");
                connStr    = secret.Value.Value;
                _cache.Set(cacheKey, connStr, TimeSpan.FromMinutes(5));
            }
            catch (Azure.RequestFailedException ex) when (ex.Status == 404)
            {
                context.Response.StatusCode = 404;
                await context.Response.WriteAsJsonAsync(new { error = $"Tenant '{tenantId}' not found." });
                return;
            }
        }

        // Store on HttpContext for downstream use
        context.Items["TenantId"]               = tenantId;
        context.Items["TenantConnectionString"] = connStr;

        await _next(context);
    }

    private static string? ResolveTenantId(HttpContext context)
    {
        // Strategy 1: JWT claim 'tenant_id'
        var jwtTenantId = context.User.FindFirst("tenant_id")?.Value;
        if (!string.IsNullOrEmpty(jwtTenantId)) return jwtTenantId;

        // Strategy 2: Subdomain (acme.yourapp.com → acme)
        var host      = context.Request.Host.Host;
        var parts     = host.Split('.');
        if (parts.Length >= 3 && parts[0] != "www") return parts[0];

        // Strategy 3: X-Tenant-ID header (for API integrations)
        if (context.Request.Headers.TryGetValue("X-Tenant-ID", out var headerTenantId))
            return headerTenantId.ToString();

        return null;
    }
}

// ── Tenant Provisioning Service ───────────────────────────────────────────────
public class TenantProvisioningService
{
    private readonly SecretClient    _kvClient;
    private readonly string          _sqlServerFqdn;

    public TenantProvisioningService(SecretClient kvClient, IConfiguration config)
    {
        _kvClient      = kvClient;
        _sqlServerFqdn = config["SqlServerFqdn"] ?? throw new InvalidOperationException("SqlServerFqdn not configured");
    }

    public async Task<string> ProvisionTenantAsync(string tenantId, string tenantName, string adminEmail)
    {
        // 1. Create SQL database for this tenant
        var dbName = $"db-tenant-{tenantId}";
        var connStr = $"Server={_sqlServerFqdn};Database={dbName};Authentication=Active Directory Managed Identity;";

        // In production: use Azure Management SDK or run SQL via admin connection
        // to CREATE DATABASE [db-tenant-{tenantId}] ... (ELASTIC_POOL)
        Console.WriteLine($"Would create database: {dbName} in elastic pool");

        // 2. Run schema migrations on new tenant DB
        Console.WriteLine($"Would run EF Core migrations on: {dbName}");

        // 3. Store connection string in Key Vault
        await _kvClient.SetSecretAsync($"tenant-{tenantId}-connstr", connStr);

        // 4. Insert tenant into master registry (separate DB)
        Console.WriteLine($"Would insert tenant '{tenantName}' into master registry");

        return dbName;
    }
}
