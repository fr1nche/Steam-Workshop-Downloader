$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$sourceFile = Join-Path $here "SteamWorkshopDownloader.ps1"

$projectRoot = $here
if ((Split-Path -Leaf $here) -ieq "Files") { $projectRoot = Split-Path -Parent $here }
$outputFile = Join-Path $projectRoot "Steam Workshop Downloader.exe"
$iconFile = Join-Path $here "app.ico"
$buildTemp = Join-Path $here ".build-temp"
if (Test-Path -LiteralPath $buildTemp) {
    Remove-Item -LiteralPath $buildTemp -Recurse -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Path $buildTemp -Force | Out-Null
try { (Get-Item -LiteralPath $buildTemp -Force).Attributes = (Get-Item -LiteralPath $buildTemp -Force).Attributes -bor [System.IO.FileAttributes]::Hidden } catch {}
$previousTemp = $env:TEMP
$previousTmp = $env:TMP
$env:TEMP = $buildTemp
$env:TMP = $buildTemp
$tempInput = Join-Path $buildTemp ("SteamWorkshopDownloader_" + [guid]::NewGuid().ToString("N") + ".ps1")

try {
    if (-not (Test-Path -LiteralPath $sourceFile)) { throw "SteamWorkshopDownloader.ps1 was not found." }

    $sourceText = [System.IO.File]::ReadAllText($sourceFile, [System.Text.Encoding]::UTF8)

    [System.IO.File]::WriteAllText($tempInput, $sourceText, (New-Object System.Text.UTF8Encoding($true)))

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    if (-not (Get-Module -ListAvailable -Name ps2exe)) {
        Write-Host "Installing PS2EXE..." -ForegroundColor Yellow
        if (-not (Get-PSRepository -Name PSGallery -ErrorAction SilentlyContinue)) { Register-PSRepository -Default }
        Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue
        Install-Module ps2exe -Scope CurrentUser -Force -AllowClobber
    }

    Import-Module ps2exe -Force
    Write-Host "Сборка русской версии Steam Workshop Downloader.exe..." -ForegroundColor Cyan

    $buildArgs = @{
        inputFile = $tempInput
        outputFile = $outputFile
        title = "Steam Workshop Downloader"
        description = "Загрузчик модов Steam Workshop"
        product = "Steam Workshop Downloader"
        version = "10.0.0.0"
        noConsole = $true
    }

    $ps2exeCommand = Get-Command Invoke-PS2EXE -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $iconFile -PathType Leaf)) {
        throw "Application icon not found: $iconFile"
    }
    if ($ps2exeCommand.Parameters.ContainsKey("iconFile")) {
        $buildArgs["iconFile"] = $iconFile
    } else {
        throw "Installed PS2EXE version does not support the iconFile parameter."
    }
    Invoke-PS2EXE @buildArgs

    if (-not (Test-Path -LiteralPath $outputFile)) { throw "The EXE file was not created." }
    Write-Host "Сборка завершена. Язык: русский." -ForegroundColor Green
    Write-Host "Файл: $outputFile" -ForegroundColor Green
} catch {
    Write-Host ("Build error: " + $_.Exception.Message) -ForegroundColor Red
    exit 1
} finally {
    if (-not [string]::IsNullOrWhiteSpace($previousTemp)) { $env:TEMP = $previousTemp }
    if (-not [string]::IsNullOrWhiteSpace($previousTmp)) { $env:TMP = $previousTmp }
    if (Test-Path -LiteralPath $buildTemp) { Remove-Item -LiteralPath $buildTemp -Recurse -Force -ErrorAction SilentlyContinue }
}
