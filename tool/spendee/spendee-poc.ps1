<#
.SYNOPSIS
Proof of concept for TREK-33: read and write Spendee data through Spendee's Firestore backend
without the web app. See docs/research/spendee-api.md.

.DESCRIPTION
Signs in with email + password (Firebase Auth), logs in to the Spendee backend to obtain the
user_uuid claim, reads the user, wallets, categories and the first wallet's transactions, and
(unless -ReadOnly) creates one transaction "REST test" of -42 in the first wallet.

Use ONLY with the Spendee test account, never the owner's real account.

Credentials come from the user environment variables SPENDEE_TEST_EMAIL and
SPENDEE_TEST_PASSWORD, or are prompted for. Tokens and the password are never printed or stored.
The result (contains test account data, no secrets) is written to -OutFile, by default
tool/spendee/out/spendee-poc.out.json (gitignored).

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File tool/spendee/spendee-poc.ps1 -ReadOnly
#>
param(
    [switch]$ReadOnly,
    [string]$OutFile = (Join-Path $PSScriptRoot 'out/spendee-poc.out.json')
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$apiKey = 'AIzaSyCCJPDxVNVFEARQ-LxH7q2aZtdQJGGFO84'
$root = 'projects/spendee-app/databases/(default)/documents'
$base = "https://firestore.googleapis.com/v1/$root"
New-Item -ItemType Directory -Force -Path (Split-Path $OutFile -Parent) | Out-Null

function Convert-FsValue($v) {
    if ($null -eq $v) { return $null }
    $p = $v.PSObject.Properties | Select-Object -First 1
    switch ($p.Name) {
        'mapValue' {
            $h = [ordered]@{}
            if ($p.Value.fields) { foreach ($f in $p.Value.fields.PSObject.Properties) { $h[$f.Name] = Convert-FsValue $f.Value } }
            return $h
        }
        'arrayValue' { return @($p.Value.values | ForEach-Object { Convert-FsValue $_ }) }
        'integerValue' { return [long]$p.Value }
        'nullValue' { return $null }
        default { return $p.Value }
    }
}
function Convert-FsDoc($d) {
    $h = [ordered]@{ _name = $d.name; _updateTime = $d.updateTime }
    if ($d.fields) { foreach ($f in $d.fields.PSObject.Properties) { $h[$f.Name] = Convert-FsValue $f.Value } }
    return $h
}
function Invoke-Json($method, $uri, $body, $headers) {
    $req = @{ Method = $method; Uri = $uri; Headers = $headers; ContentType = 'application/json; charset=utf-8' }
    if ($null -ne $body) { $req.Body = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 20 -Compress)) }
    Invoke-RestMethod @req
}

$out = [ordered]@{ steps = [ordered]@{} }
try {
    # Credentials: env vars SPENDEE_TEST_EMAIL / SPENDEE_TEST_PASSWORD (set by the user), else prompt.
    $email = $env:SPENDEE_TEST_EMAIL
    $pwd = $env:SPENDEE_TEST_PASSWORD
    if (-not $email) { $email = Read-Host 'Spendee test email' }
    if (-not $pwd) {
        $sec = Read-Host 'Spendee test password' -AsSecureString
        $pwd = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
    }

    # 1. Sign in
    $auth = Invoke-Json POST "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=$apiKey" @{ email = $email; password = $pwd; returnSecureToken = $true } @{}
    $pwd = $null
    $out.steps.signIn = 'ok'
    $out.firebaseUid = $auth.localId

    # 1b. Spendee backend login (sets the user_uuid custom claim), then refresh the ID token
    $spHeaders = @{ Authorization = "Bearer $($auth.idToken)"; 'Spendee-Platform' = 'web'; 'Spendee-Version' = 'master' }
    $loginData = @{ global_currency = 'CZK'; default_wallet_name = 'Wallet'; timezone = 'Europe/Prague'; platform = 'web'; version = 'master'; locale = 'en_US' }
    $login = Invoke-Json POST 'https://api.spendee.com/v3/auth/login' $loginData $spHeaders
    $out.steps.spendeeLogin = 'ok'
    $out.loginResponseKeys = @($login.PSObject.Properties.Name)
    $out.loginUserProfileKeys = @($login.user_profile.PSObject.Properties.Name)
    $refresh = Invoke-RestMethod -Method POST -Uri "https://securetoken.googleapis.com/v1/token?key=$apiKey" -ContentType 'application/x-www-form-urlencoded' -Body "grant_type=refresh_token&refresh_token=$($auth.refreshToken)"
    $idToken = $refresh.id_token
    $payload = $idToken.Split('.')[1].Replace('-', '+').Replace('_', '/')
    switch ($payload.Length % 4) { 2 { $payload += '==' } 3 { $payload += '=' } }
    $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
    $out.claimNames = @($claims.PSObject.Properties.Name)
    $uid = $claims.user_uuid
    if (-not $uid) { throw 'No user_uuid claim in refreshed token' }
    $out.steps.refresh = 'ok'
    $out.uid = $uid
    $h = @{ Authorization = "Bearer $idToken" }

    # 2. Read user doc, wallets, categories
    $out.user = Convert-FsDoc (Invoke-Json GET "$base/users/$uid" $null $h)
    $wallets = Invoke-Json GET "$base/users/$uid/wallets" $null $h
    $out.wallets = @($wallets.documents | ForEach-Object { Convert-FsDoc $_ })
    $cats = Invoke-Json GET "$base/users/$uid/categories?pageSize=300" $null $h
    $out.categories = @($cats.documents | ForEach-Object { Convert-FsDoc $_ })
    $out.steps.read = 'ok'

    # 3. Read transactions of the first wallet
    $walletId = ($wallets.documents[0].name -split '/')[-1]
    $txs = Invoke-Json GET "$base/users/$uid/wallets/$walletId/transactions" $null $h
    $out.transactionsBefore = @($txs.documents | ForEach-Object { Convert-FsDoc $_ })

    if ($ReadOnly) { return }

    # 4. Create a transaction like the web app does (copy category + USD rate from an existing expense)
    $tpl = $out.transactionsBefore | Where-Object { [decimal]$_.amount -lt 0 } | Select-Object -First 1
    $amount = [decimal]'-42'
    $rate = [decimal]$tpl.usdValue.exchangeRate
    $usdAmount = [decimal]::Round([decimal]$tpl.usdValue.amount / [decimal]$tpl.amount * $amount, 8)
    $txId = [guid]::NewGuid().ToString()
    $docName = "$root/users/$uid/wallets/$walletId/transactions/$txId"
    $now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $fields = @{
        type                 = @{ stringValue = 'regular' }
        category             = @{ stringValue = $tpl.category }
        note                 = @{ stringValue = 'REST test' }
        amount               = @{ stringValue = $amount.ToString([Globalization.CultureInfo]::InvariantCulture) }
        usdValue             = @{ mapValue = @{ fields = @{
                    exchangeRate = @{ stringValue = $rate.ToString([Globalization.CultureInfo]::InvariantCulture) }
                    amount       = @{ stringValue = $usdAmount.ToString([Globalization.CultureInfo]::InvariantCulture).TrimEnd('0').TrimEnd('.') } } } }
        madeAt               = @{ timestampValue = $now }
        madeAtTimezone       = @{ stringValue = 'Europe/Prague' }
        madeAtTimezoneOffset = @{ integerValue = '3600' }
        path                 = @{ mapValue = @{ fields = @{
                    user = @{ stringValue = $uid }; wallet = @{ stringValue = $walletId }; transaction = @{ stringValue = $txId } } } }
        author               = @{ stringValue = $uid }
        modelVersion         = @{ integerValue = '1' }
    }
    $commit = @{ writes = @(@{
                update           = @{ name = $docName; fields = $fields }
                currentDocument  = @{ exists = $false }
                updateTransforms = @(@{ fieldPath = 'updatedAt'; setToServerValue = 'REQUEST_TIME' })
            }) }
    $out.createRequestFields = $fields
    $res = Invoke-Json POST "https://firestore.googleapis.com/v1/projects/spendee-app/databases/(default)/documents:commit" $commit $h
    $out.steps.create = 'ok'
    $out.commitTime = $res.commitTime

    # 5. Read it back
    $out.createdTransaction = Convert-FsDoc (Invoke-Json GET "https://firestore.googleapis.com/v1/$docName" $null $h)
    $out.steps.readBack = 'ok'
}
catch {
    $msg = $_.Exception.Message
    if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $msg += ' | ' + $_.ErrorDetails.Message }
    elseif ($_.Exception.Response) {
        try { $msg += ' | ' + (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } catch {}
    }
    $out.failedAt = $_.InvocationInfo.ScriptLineNumber
    $out.error = $msg
}
finally {
    $out | ConvertTo-Json -Depth 20 | Out-File -FilePath $OutFile -Encoding utf8
    Write-Host "Done. Steps: $(($out.steps.Keys) -join ', ')"
    if ($out.error) { Write-Host "Error: $($out.error)" }
    Write-Host "Result: $OutFile"
}
