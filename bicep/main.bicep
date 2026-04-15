// main.bicep
// Multi-Tenant SaaS App: App Service + SQL Elastic Pool + Key Vault + Redis

@description('Azure region')
param location string = resourceGroup().location

@allowed(['dev', 'test', 'prod'])
param environment string = 'dev'

param sqlAdminLogin string
@secure()
param sqlAdminPassword string

var prefix       = 'saas-${environment}'
var uniqueSuffix = uniqueString(resourceGroup().id)

// ── Key Vault (one secret per tenant connection string) ───────────────────────
resource keyVault 'Microsoft.KeyVault/vaults@2023-02-01' = {
  name: 'kv-${replace(prefix,'-','')}${uniqueSuffix}'
  location: location
  properties: {
    sku: { family: 'A', name: 'standard' }
    tenantId: subscription().tenantId
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: environment == 'prod' ? 90 : 7
    enablePurgeProtection: environment == 'prod' ? true : false
  }
}

// ── App Insights ──────────────────────────────────────────────────────────────
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: 'law-${prefix}-${uniqueSuffix}'
  location: location
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: 30 }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-${prefix}-${uniqueSuffix}'
  location: location
  kind: 'web'
  properties: { Application_Type: 'web', WorkspaceResourceId: logAnalytics.id }
}

// ── SQL Server + Elastic Pool (one DB per tenant) ─────────────────────────────
resource sqlServer 'Microsoft.Sql/servers@2022-05-01-preview' = {
  name: 'sql-${prefix}-${uniqueSuffix}'
  location: location
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    minimalTlsVersion: '1.2'
  }
}

resource sqlFirewall 'Microsoft.Sql/servers/firewallRules@2022-05-01-preview' = {
  parent: sqlServer
  name: 'AllowAzureServices'
  properties: { startIpAddress: '0.0.0.0', endIpAddress: '0.0.0.0' }
}

resource elasticPool 'Microsoft.Sql/servers/elasticPools@2022-05-01-preview' = {
  parent: sqlServer
  name: 'ep-${prefix}'
  location: location
  sku: {
    name: environment == 'prod' ? 'StandardPool' : 'BasicPool'
    tier: environment == 'prod' ? 'Standard' : 'Basic'
    capacity: environment == 'prod' ? 100 : 50   // eDTUs
  }
  properties: {
    perDatabaseSettings: {
      minCapacity: environment == 'prod' ? 10 : 0
      maxCapacity: environment == 'prod' ? 50 : 5
    }
  }
}

// Master database (tenant registry — not in elastic pool)
resource masterDb 'Microsoft.Sql/servers/databases@2022-05-01-preview' = {
  parent: sqlServer
  name: 'db-master'
  location: location
  sku: { name: 'Basic', tier: 'Basic' }
  properties: { collation: 'SQL_Latin1_General_CP1_CI_AS' }
}

// ── App Service (single app serves all tenants) ───────────────────────────────
resource appPlan 'Microsoft.Web/serverfarms@2022-09-01' = {
  name: 'asp-${prefix}-${uniqueSuffix}'
  location: location
  sku: { name: environment == 'prod' ? 'P2v3' : 'B2' }
}

resource appService 'Microsoft.Web/sites@2022-09-01' = {
  name: 'app-${prefix}-${uniqueSuffix}'
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: appPlan.id
    httpsOnly: true
    siteConfig: {
      appSettings: [
        { name: 'APPINSIGHTS_INSTRUMENTATIONKEY', value: appInsights.properties.InstrumentationKey }
        { name: 'KeyVaultUrl',                    value: keyVault.properties.vaultUri }
        { name: 'SqlServerFqdn',                  value: sqlServer.properties.fullyQualifiedDomainName }
        { name: 'ASPNETCORE_ENVIRONMENT',         value: environment }
      ]
    }
  }
}

// Grant App Managed Identity: Key Vault Secrets User (reads per-tenant conn strings)
var kvSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'
resource appKvRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(keyVault.id, appService.id, kvSecretsUserRoleId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRoleId)
    principalId: appService.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// ── Outputs ───────────────────────────────────────────────────────────────────
output appServiceName string        = appService.name
output appServiceUrl string         = 'https://${appService.properties.defaultHostName}'
output sqlServerFqdn string         = sqlServer.properties.fullyQualifiedDomainName
output elasticPoolName string       = elasticPool.name
output keyVaultUri string           = keyVault.properties.vaultUri
output appPrincipalId string        = appService.identity.principalId
