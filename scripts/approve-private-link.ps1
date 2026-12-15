<#
.SYNOPSIS
  Finishes the private network setup after main.bicep is deployed.

.DESCRIPTION
  1. Approves Azure Front Door's Private Link connection to the API Management gateway.
  2. Re-saves the Front Door route, so Front Door pushes it to its edge now that the private link is approved.
  3. Turns off public network access on API Management, so Front Door's private link is the only way in.

  Bicep can't approve a private endpoint connection on the target resource, so this step runs separately.

.EXAMPLE
  ./scripts/approve-private-link.ps1 -ResourceGroup rg-genie -ApimName contoso-genie-apim -FrontDoorProfile contoso-genie-afd -FrontDoorEndpoint contoso-genie-gw
#>
param(
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $ApimName,
    [string] $FrontDoorProfile,
    [string] $FrontDoorEndpoint,
    [switch] $KeepPublicAccess
)

$ErrorActionPreference = 'Stop'
$apimId = az apim show -g $ResourceGroup -n $ApimName --query id -o tsv
if (-not $apimId) { throw "API Management '$ApimName' not found in '$ResourceGroup'." }

$pending = az network private-endpoint-connection list --id $apimId `
    --query "[?properties.privateLinkServiceConnectionState.status=='Pending'].id" -o tsv
if (-not $pending) {
    $approved = az network private-endpoint-connection list --id $apimId `
        --query "[?properties.privateLinkServiceConnectionState.status=='Approved'] | length(@)" -o tsv
    if ([int]$approved -gt 0) { Write-Host 'Front Door private connection is already approved.' }
    else { Write-Host 'No private endpoint connections yet. Front Door may still be creating its request; wait a few minutes and run again.' }
} else {
    foreach ($id in $pending) {
        az network private-endpoint-connection approve --id $id --description 'Approved for Azure Front Door' | Out-Null
        Write-Host "Approved $id"
    }
}

if ($FrontDoorProfile -and $FrontDoorEndpoint) {
    # Routes created before the private link is approved aren't pushed to Front Door's edge (404 with X-Cache: CONFIG_NOCACHE).
    az afd route update -g $ResourceGroup --profile-name $FrontDoorProfile --endpoint-name $FrontDoorEndpoint `
        --route-name all --https-redirect Disabled --forwarding-protocol HttpsOnly -o none
    if ($LASTEXITCODE -ne 0) { throw 'Could not re-save the Front Door route.' }
    Write-Host 'Front Door route re-saved. It can take a few minutes to reach the edge.'
}

if (-not $KeepPublicAccess) {
    # az apim update uses an API version Premium v2 doesn't accept, so call the REST API directly.
    $bodyFile = New-TemporaryFile
    '{"properties":{"publicNetworkAccess":"Disabled"}}' | Set-Content $bodyFile -NoNewline
    az rest --method patch --url "https://management.azure.com$apimId`?api-version=2024-05-01" --body "@$bodyFile" --headers 'Content-Type=application/json' -o none
    $exit = $LASTEXITCODE; Remove-Item $bodyFile
    if ($exit -ne 0) { throw 'Could not turn off public network access on API Management.' }
    Write-Host 'Public network access on API Management is now off.'
}
