# Steam Workshop Collection Downloader - Windows PowerShell 5.1+
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Resolve the application folder in both normal PowerShell and PS2EXE builds.
# PS2EXE may leave PSScriptRoot and MyInvocation.MyCommand.Path empty.
$script:AppDir = $null
if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    $script:AppDir = $PSScriptRoot
}
if ([string]::IsNullOrWhiteSpace($script:AppDir)) {
    try {
        $scriptPath = [string]$MyInvocation.MyCommand.Path
        if (-not [string]::IsNullOrWhiteSpace($scriptPath)) {
            $script:AppDir = [System.IO.Path]::GetDirectoryName($scriptPath)
        }
    } catch {}
}
if ([string]::IsNullOrWhiteSpace($script:AppDir)) {
    try {
        $processPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if (-not [string]::IsNullOrWhiteSpace($processPath)) {
            $script:AppDir = [System.IO.Path]::GetDirectoryName($processPath)
        }
    } catch {}
}
if ([string]::IsNullOrWhiteSpace($script:AppDir)) {
    $script:AppDir = [System.AppDomain]::CurrentDomain.BaseDirectory
}
if ([string]::IsNullOrWhiteSpace($script:AppDir)) {
    $script:AppDir = [Environment]::GetFolderPath("LocalApplicationData")
}
if ([string]::IsNullOrWhiteSpace($script:AppDir)) {
    $script:AppDir = [Environment]::CurrentDirectory
}
if ([string]::IsNullOrWhiteSpace($script:AppDir)) {
    $script:AppDir = "C:\\"
}
$localAppData = [Environment]::GetFolderPath("LocalApplicationData")
if ([string]::IsNullOrWhiteSpace($localAppData)) { $localAppData = $script:AppDir }
$tempDirectory = [System.IO.Path]::GetTempPath()
if ([string]::IsNullOrWhiteSpace($tempDirectory)) { $tempDirectory = $script:AppDir }
$script:SteamCmd = [System.IO.Path]::Combine($localAppData, "SteamWorkshopDownloader\\steamcmd\\steamcmd.exe")
$script:SteamCmdDir = [System.IO.Path]::GetDirectoryName([string]$script:SteamCmd)
$script:CurrentProcess = $null
$script:LogPath = [System.IO.Path]::Combine($tempDirectory, "SteamWorkshopDownloader.log")
$script:ErrPath = [System.IO.Path]::Combine($tempDirectory, "SteamWorkshopDownloader.err.log")
$script:LastLogLength = 0

function Get-SwdCombinedPath([string]$BasePath, [string]$ChildPath) {
    if ([string]::IsNullOrWhiteSpace($BasePath)) {
        throw "Не удалось определить базовую папку для пути '$ChildPath'."
    }
    if ([string]::IsNullOrWhiteSpace($ChildPath)) {
        throw "Не задано имя файла или папки."
    }
    return [System.IO.Path]::Combine($BasePath, $ChildPath)
}

function Get-SwdDefaultDownloadFolder {
    $documents = [Environment]::GetFolderPath("MyDocuments")
    if ([string]::IsNullOrWhiteSpace($documents)) {
        $profile = [Environment]::GetFolderPath("UserProfile")
        if (-not [string]::IsNullOrWhiteSpace($profile)) {
            $documents = [System.IO.Path]::Combine($profile, "Documents")
        }
    }
    if ([string]::IsNullOrWhiteSpace($documents)) {
        $documents = $script:AppDir
    }
    return [System.IO.Path]::Combine($documents, "Steam Workshop Mods")
}

function Get-CollectionId([string]$Url) {
    $m = [regex]::Match($Url, '(?:\?|&)id=(\d+)', 'IgnoreCase')
    if (-not $m.Success) { throw "Не удалось найти ID сборки. Вставь полную ссылку Steam Workshop." }
    return $m.Groups[1].Value
}
function Get-CollectionItems([string]$CollectionId) {
    $body = @{ collectioncount = "1"; "publishedfileids[0]" = $CollectionId }
    $r = Invoke-RestMethod -Uri "https://api.steampowered.com/ISteamRemoteStorage/GetCollectionDetails/v1/" -Method Post -Body $body -TimeoutSec 30
    $d = $r.response.collectiondetails | Select-Object -First 1
    if (-not $d -or "$($d.result)" -ne "1") { throw "Steam не смог открыть сборку. Возможно, она закрытая или удалена." }
    $ids = @($d.children | ForEach-Object { "$($_.publishedfileid)" } | Where-Object { $_ -match '^\d+$' } | Select-Object -Unique)
    if ($ids.Count -eq 0) { throw "В сборке не найдено доступных элементов." }
    return ,$ids
}
function Get-AppId([string[]]$Ids) {
    # Query item metadata in small batches; consumer_app_id identifies the Workshop game.
    $all = @()
    for ($i=0; $i -lt $Ids.Count; $i += 100) {
        $end = [Math]::Min($i + 99, $Ids.Count - 1)
        $batch = @($Ids[$i..$end])
        $body = @{ itemcount = "$($batch.Count)" }
        for ($j=0; $j -lt $batch.Count; $j++) { $body["publishedfileids[$j]"] = $batch[$j] }
        $r = Invoke-RestMethod -Uri "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/" -Method Post -Body $body -TimeoutSec 30
        $all += @($r.response.publishedfiledetails)
    }
    $appIds = @($all | Where-Object { "$($_.consumer_app_id)" -match '^\d+$' -and "$($_.consumer_app_id)" -ne "0" } |
        ForEach-Object { "$($_.consumer_app_id)" } | Select-Object -Unique)
    if ($appIds.Count -eq 0) { throw "Не удалось определить игру по элементам сборки. Steam не вернул AppID." }
    if ($appIds.Count -gt 1) { throw "В сборке обнаружены элементы разных игр. Автоматическая загрузка такой сборки небезопасна." }
    return $appIds[0]
}
function Ensure-SteamCmd {
    if (Test-Path $script:SteamCmd) { return }
    New-Item -ItemType Directory -Force -Path $script:SteamCmdDir | Out-Null
    $zip = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "steamcmd_download.zip")
    $statusLabel.Text = "Скачиваю официальный SteamCMD…"
    Invoke-WebRequest -Uri "https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $script:SteamCmdDir -Force
    Remove-Item $zip -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path $script:SteamCmd)) { throw "SteamCMD не удалось установить." }
    # Let SteamCMD finish its first-time self-update before six isolated worker copies are created.
    $bootstrap = Start-Process -FilePath $script:SteamCmd -ArgumentList "+quit" -WorkingDirectory $script:SteamCmdDir -PassThru -Wait -WindowStyle Hidden
    if ($bootstrap.ExitCode -ne 0) { throw "Первичный запуск SteamCMD завершился с кодом $($bootstrap.ExitCode)." }
}
function Add-Log([string]$Text) {
    $logBox.AppendText($Text + [Environment]::NewLine)
    $logBox.SelectionStart = $logBox.TextLength
    $logBox.ScrollToCaret()
}

function Get-ModManifest([string]$Folder) {
    if (-not (Test-Path $Folder -PathType Container)) { return @() }
    $root = (Resolve-Path $Folder).Path.TrimEnd('\')
    $files = @(Get-ChildItem -Path $Folder -File -Recurse -Force | Sort-Object FullName)
    $result = @()
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($root.Length).TrimStart('\')
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        $result += [pscustomobject]@{ Path = $relative; Length = [long]$file.Length; SHA256 = $hash }
    }
    return ,$result
}
function Test-ModIntegrity([string]$Folder, [string]$ManifestPath) {
    if (-not (Test-Path $ManifestPath -PathType Leaf)) { return $false }
    try {
        $saved = @(Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        if ($saved.Count -eq 0) { return $false }
        foreach ($entry in $saved) {
            $filePath = Get-SwdCombinedPath $Folder ([string]$entry.Path)
            if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) { return $false }
            $file = Get-Item -LiteralPath $filePath
            if ([long]$file.Length -ne [long]$entry.Length) { return $false }
            if ((Get-FileHash -LiteralPath $filePath -Algorithm SHA256).Hash -ne [string]$entry.SHA256) { return $false }
        }
        return $true
    } catch { return $false }
}
function Save-ModManifest([string]$Folder, [string]$ManifestPath) {
    $manifest = @(Get-ModManifest $Folder)
    if ($manifest.Count -eq 0) { throw "Невозможно создать контрольную сумму: папка мода пуста." }
    $manifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ManifestPath -Encoding UTF8
}

function Set-Lane([int]$Slot, [string]$Text, [bool]$Running) {
    # Worker details are intentionally kept in the background; only overall progress is shown.
}

function Start-WorkerJob([int]$Slot, $Job) {
    $worker = $script:Workers[$Slot]
    $item = [string]$Job.Id
    $attempt = [int]$Job.Attempt
    $workerRoot = Get-SwdCombinedPath $script:WorkRoot ("worker" + ($Slot + 1))
    $cmdDir = Get-SwdCombinedPath $workerRoot "steamcmd"
    $installRoot = Get-SwdCombinedPath $workerRoot "install"
    New-Item -ItemType Directory -Force -Path $workerRoot, $cmdDir, $installRoot | Out-Null

    if (-not (Test-Path (Get-SwdCombinedPath $cmdDir "steamcmd.exe"))) {
        Get-ChildItem -Path $script:SteamCmdDir -Force | Copy-Item -Destination $cmdDir -Recurse -Force
    }

    $oldItem = Get-SwdCombinedPath $installRoot "steamapps\workshop\content\$($script:AppId)\$item"
    if (Test-Path $oldItem) { Remove-Item $oldItem -Recurse -Force -ErrorAction SilentlyContinue }

    $log = Get-SwdCombinedPath $workerRoot "steamcmd-out.log"
    $err = Get-SwdCombinedPath $workerRoot "steamcmd-err.log"
    Remove-Item $log, $err -Force -ErrorAction SilentlyContinue

    $exe = Get-SwdCombinedPath $cmdDir "steamcmd.exe"
    $args = "+force_install_dir `"$installRoot`" +login anonymous +workshop_download_item $($script:AppId) $item +quit"
    try {
        $proc = Start-Process -FilePath $exe -ArgumentList $args -WorkingDirectory $cmdDir `
            -RedirectStandardOutput $log -RedirectStandardError $err -PassThru -WindowStyle Hidden
        $worker.Process = $proc
        $worker.Item = $item
        $worker.Attempt = $attempt
        $worker.Log = $log
        $worker.Err = $err
        $worker.LastOut = 0
        $worker.LastErr = 0
        $worker.InstallRoot = $installRoot
        Set-Lane $Slot "ID $item — попытка $attempt/3" $true
        Add-Log "Поток $($Slot + 1): запущен мод $item (попытка $attempt/3)"
    } catch {
        Add-Log "Поток $($Slot + 1): не удалось запустить $item — $($_.Exception.Message)"
        if ($attempt -lt 3) {
            $script:Queue.Enqueue(@{ Id = $item; Attempt = ($attempt + 1) })
        } else {
            $script:FailedIds.Add($item)
        }
        $worker.Process = $null
        Set-Lane $Slot "ожидание" $false
    }
}

function Start-FreeWorkers {
    for ($slot = 0; $slot -lt $script:MaxWorkers; $slot++) {
        if (-not $script:Workers[$slot].Process -and -not $script:Workers[$slot].FinalizeJob -and $script:Queue.Count -gt 0) {
            $job = $script:Queue.Dequeue()
            Start-WorkerJob $slot $job
        }
    }
}

function Start-FinalizeJob([int]$Slot, $Worker) {
    $source = Get-SwdCombinedPath $Worker.InstallRoot "steamapps\workshop\content\$($script:AppId)\$($Worker.Item)"
    $destination = $script:DownloadTarget
    $manifestPath = Get-SwdCombinedPath $script:DownloadTarget (".integrity_" + [string]$Worker.Item + ".json")
    $item = [string]$Worker.Item

    $Worker.FinalizeJob = Start-Job -ArgumentList $source, $destination, $manifestPath, $item -ScriptBlock {
        param($src, $dst, $manifest, $id)
        try {
            if (-not (Test-Path -LiteralPath $src -PathType Container)) { throw "Папка загрузки не найдена." }
            $modsDir = [System.IO.Path]::Combine([string]$src, "mods")
            if (-not (Test-Path -LiteralPath $modsDir -PathType Container)) {
                # Not every Workshop item is packaged as a game "mods" folder.
                # Keep the SteamCMD download intact instead of failing/retrying it.
                $rawFiles = @(Get-ChildItem -LiteralPath $src -Force -ErrorAction Stop)
                if ($rawFiles.Count -eq 0) { throw "SteamCMD создал пустую папку загрузки." }
                $rawTarget = [System.IO.Path]::Combine([string]$dst, ("WorkshopItem_" + $id))
                if (Test-Path -LiteralPath $rawTarget) {
                    Remove-Item -LiteralPath $rawTarget -Recurse -Force
                }
                Move-Item -LiteralPath $src -Destination $rawTarget -Force
                return [pscustomobject]@{
                    Success = $true
                    Item = $id
                    Raw = $true
                    Error = ""
                }
            }
            $modEntries = @(Get-ChildItem -LiteralPath $modsDir -Directory -Force -ErrorAction Stop)
            if ($modEntries.Count -eq 0) {
                # Keep the downloaded Workshop payload if it has no child mod folders.
                $rawTarget = [System.IO.Path]::Combine([string]$dst, ("WorkshopItem_" + $id))
                if (Test-Path -LiteralPath $rawTarget) {
                    Remove-Item -LiteralPath $rawTarget -Recurse -Force
                }
                Move-Item -LiteralPath $src -Destination $rawTarget -Force
                return [pscustomobject]@{
                    Success = $true
                    Item = $id
                    Raw = $true
                    Error = ""
                }
            }

            # Hash the downloaded files in place. The previous implementation copied
            # every mod to %TEMP%, hashed the copy, then moved it again. That caused
            # large extra disk I/O. Hash once in the SteamCMD download directory.
            $manifestEntries = New-Object 'System.Collections.Generic.List[object]'

            foreach ($entry in $modEntries) {
                $sourceMod = [string]$entry.FullName
                $sourceRoot = (Resolve-Path -LiteralPath $sourceMod).Path.TrimEnd('\')
                $files = @(Get-ChildItem -LiteralPath $sourceMod -File -Recurse -Force)
                foreach ($file in $files) {
                    $relativeWithinMod = $file.FullName.Substring($sourceRoot.Length).TrimStart('\')
                    $relative = [System.IO.Path]::Combine([string]$entry.Name, [string]$relativeWithinMod)
                    $manifestEntries.Add([pscustomobject]@{
                        Path = $relative
                        Length = [long]$file.Length
                        SHA256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
                    })
                }
            }
            if ($manifestEntries.Count -eq 0) { throw "В папках модов нет файлов." }

            # Move downloaded folders directly into the destination.
            # On the same drive this avoids copying the full mod data a second time.
            foreach ($entry in $modEntries) {
                $targetMod = [System.IO.Path]::Combine([string]$dst, [string]$entry.Name)
                if (Test-Path -LiteralPath $targetMod) {
                    Remove-Item -LiteralPath $targetMod -Recurse -Force
                }
                Move-Item -LiteralPath $entry.FullName -Destination $targetMod
            }

            $manifestArray = $manifestEntries.ToArray()
            ConvertTo-Json -InputObject $manifestArray -Depth 4 | Set-Content -LiteralPath "$manifest.partial" -Encoding UTF8
            Move-Item -LiteralPath "$manifest.partial" -Destination $manifest -Force
            [pscustomobject]@{ Success = $true; Item = $id; Error = "" }
        } catch {
            if ($temp -and (Test-Path -LiteralPath $temp)) {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path "$manifest.partial") { Remove-Item -LiteralPath "$manifest.partial" -Force -ErrorAction SilentlyContinue }
            [pscustomobject]@{ Success = $false; Item = $id; Error = $_.Exception.Message }
        }
    }
}
function Finish-Download {
    $timer.Stop()
    $progressBar.Style = "Blocks"
    $progressBar.Value = $progressBar.Maximum
    $progressText.Text = "$($script:DownloadedCount + $script:SkippedCount + $script:FailedIds.Count) из $($progressBar.Maximum)"
    Add-Log ""
    Add-Log "Завершено. Скачано в этом запуске: $($script:DownloadedCount)"
    Add-Log "Пропущено уже скачанных: $($script:SkippedCount)"
    Add-Log "Не удалось после 3 попыток: $($script:FailedIds.Count)"
    if ($script:FailedIds.Count -gt 0) { Add-Log ("Ошибочные ID: " + ($script:FailedIds -join ", ")) }
    $statusLabel.Text = "ГОТОВО"
    $statusLabel.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $startButton.Enabled = $true
    $browseButton.Enabled = $true
    for ($i=0; $i -lt $script:MaxWorkers; $i++) { Set-Lane $i "завершён" $false }
}

function Start-Download {
    try {
        $url = $urlBox.Text.Trim()
        $dest = $destBox.Text.Trim()
        if (-not $url) { throw "Вставь ссылку на коллекцию или отдельный мод." }
        if (-not $dest) { throw "Выбери папку для сохранения." }
        $sourceId = Get-CollectionId $url
        $downloadMode = if ($modeBox.SelectedIndex -eq 1) { "Отдельный мод" } else { "Коллекция" }
        New-Item -ItemType Directory -Force -Path $dest | Out-Null

        $script:DownloadDestination = $dest
        $script:WorkRoot = [System.IO.Path]::Combine($localAppData, "SteamWorkshopDownloader\parallel")
        New-Item -ItemType Directory -Force -Path $script:WorkRoot | Out-Null
        $script:MaxWorkers = if ($downloadMode -eq "Отдельный мод") { 1 } else { [int]$script:SelectedThreads }
        $script:DownloadedCount = 0
        $script:SkippedCount = 0
        $script:FailedIds = New-Object System.Collections.Generic.List[string]
        $script:Queue = New-Object System.Collections.Queue
        $script:Workers = @()
        $script:PreparationJob = $null
        $script:PreparationPending = $true

        $startButton.Enabled = $false
        $browseButton.Enabled = $false
        $progressBar.Style = "Marquee"
        $progressText.Text = "Подготовка..."
        $statusLabel.Text = "Получаю список модов и проверяю файлы в фоне…"
        Add-Log "Подготовка режима «$downloadMode», ID $sourceId в фоновом режиме."
        $script:PreparationJob = Start-Job -ArgumentList $sourceId, $downloadMode, $dest, $script:SteamCmd, $script:SteamCmdDir, $localAppData -ScriptBlock {
            param($sourceId, $mode, $destination, $steamCmdPath, $steamCmdDir, $localAppData)
            try {
                if ($mode -eq "Отдельный мод") {
                    $ids = @([string]$sourceId)
                } else {
                    $body = @{ collectioncount = "1"; "publishedfileids[0]" = [string]$sourceId }
                    $response = Invoke-RestMethod -Uri "https://api.steampowered.com/ISteamRemoteStorage/GetCollectionDetails/v1/" -Method Post -Body $body -TimeoutSec 40
                    $detail = $response.response.collectiondetails | Select-Object -First 1
                    if (-not $detail -or "$($detail.result)" -ne "1") { throw "Steam не смог открыть коллекцию. Возможно, она закрытая или удалена." }
                    $ids = @($detail.children | ForEach-Object { "$($_.publishedfileid)" } | Where-Object { $_ -match '^\d+$' } | Select-Object -Unique)
                    if ($ids.Count -eq 0) { throw "В коллекции не найдено доступных элементов." }
                }

                $allDetails = @()
                for ($offset=0; $offset -lt $ids.Count; $offset+=100) {
                    $last = [Math]::Min($offset+99,$ids.Count-1)
                    $batch = @($ids[$offset..$last])
                    $detailsBody = @{ itemcount = "$($batch.Count)" }
                    for ($j=0; $j -lt $batch.Count; $j++) { $detailsBody["publishedfileids[$j]"] = $batch[$j] }
                    $detailsResponse = Invoke-RestMethod -Uri "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/" -Method Post -Body $detailsBody -TimeoutSec 40
                    $allDetails += @($detailsResponse.response.publishedfiledetails)
                }
                $appIds = @($allDetails | Where-Object { "$($_.consumer_app_id)" -match '^\d+$' -and "$($_.consumer_app_id)" -ne "0" } | ForEach-Object { "$($_.consumer_app_id)" } | Select-Object -Unique)
                if ($appIds.Count -ne 1) { throw "Не удалось однозначно определить AppID игры." }
                $appId = $appIds[0]

                if (-not (Test-Path -LiteralPath $steamCmdPath -PathType Leaf)) {
                    New-Item -ItemType Directory -Force -Path $steamCmdDir | Out-Null
                    $zipPath = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "swd_steamcmd.zip")
                    Invoke-WebRequest -Uri "https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip" -OutFile $zipPath -UseBasicParsing -TimeoutSec 120
                    Expand-Archive -LiteralPath $zipPath -DestinationPath $steamCmdDir -Force
                    Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
                    if (-not (Test-Path -LiteralPath $steamCmdPath -PathType Leaf)) { throw "SteamCMD не удалось установить." }
                    $bootstrap = Start-Process -FilePath $steamCmdPath -ArgumentList "+quit" -WorkingDirectory $steamCmdDir -PassThru -Wait -WindowStyle Hidden
                    if ($bootstrap.ExitCode -ne 0) { throw "Первичный запуск SteamCMD завершился с ошибкой." }
                }

                # Resolve the game's display name from the Steam Store API.
                # If Steam Store is temporarily unavailable, keep the download working
                # with a safe fallback folder name that still includes the AppID.
                $gameName = ""
                try {
                    $appInfoResponse = Invoke-RestMethod -Uri "https://store.steampowered.com/api/appdetails?appids=$appId&filters=basic" -Method Get -TimeoutSec 20
                    $appProperty = $appInfoResponse.PSObject.Properties[[string]$appId]
                    if ($appProperty -and $appProperty.Value -and $appProperty.Value.success -and $appProperty.Value.data.name) {
                        $gameName = [string]$appProperty.Value.data.name
                    }
                } catch {
                    $gameName = ""
                }
                if ([string]::IsNullOrWhiteSpace($gameName)) { $gameName = "Игра" }
                # Windows folder names cannot contain these characters.
                $safeGameName = ($gameName -replace '[<>:"/\\|?*]', '_').Trim().TrimEnd('.')
                if ([string]::IsNullOrWhiteSpace($safeGameName)) { $safeGameName = "Игра" }
                $folderName = "$safeGameName - $appId"
                $target = [System.IO.Path]::Combine($destination, $folderName)
                New-Item -ItemType Directory -Force -Path $target | Out-Null
                $queue = @()
                $skipped = 0
                foreach ($item in $ids) {
                    $manifestPath = [System.IO.Path]::Combine($target, ".integrity_$item.json")
                    $valid = $false
                    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
                        try {
                            $manifest = @(Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json)
                            $valid = ($manifest.Count -gt 0)
                            foreach ($entry in $manifest) {
                                if (-not $valid) { break }
                                $filePath = [System.IO.Path]::Combine($target, [string]$entry.Path)
                                if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) { $valid = $false; break }
                                $file = Get-Item -LiteralPath $filePath
                                if ([long]$file.Length -ne [long]$entry.Length) { $valid = $false; break }
                                if ((Get-FileHash -LiteralPath $filePath -Algorithm SHA256).Hash -ne [string]$entry.SHA256) { $valid = $false; break }
                            }
                        } catch { $valid = $false }
                    }
                    if ($valid) { $skipped++ } else { $queue += [string]$item }
                }
                if ($queue.Count -eq 0 -and $skipped -eq 0) {
                    throw "Steam вернул $($ids.Count) элементов, но очередь загрузки оказалась пустой. Проверьте доступность модов и их AppID."
                }
                [pscustomobject]@{
                    Success = $true
                    Ids = [string[]]$ids
                    AppId = [string]$appId
                    GameName = [string]$gameName
                    FolderName = [string]$folderName
                    Target = [string]$target
                    Queue = [string[]]$queue
                    Skipped = [int]$skipped
                    SourceCount = [int]$ids.Count
                    DetailCount = [int]$allDetails.Count
                    Error = ""
                }
            } catch {
                [pscustomobject]@{ Success=$false; Error=$_.Exception.Message; Detail=$_.Exception.ToString() }
            }
        }
        $timer.Start()
    } catch {
        $statusLabel.Text = "Ошибка."
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, "Steam Workshop Downloader", "OK", "Error") | Out-Null
        $startButton.Enabled = $true
        $browseButton.Enabled = $true
    }
}

$script:SelectedThreads = 6

$form = New-Object System.Windows.Forms.Form
$form.Text = "Steam Workshop Downloader v10.0"
$form.Size = New-Object System.Drawing.Size(760,555)
$form.MinimumSize = New-Object System.Drawing.Size(680,515)
$form.StartPosition = "CenterScreen"
# Set the window/taskbar icon. The EXE builder embeds app.ico into the executable;
# extract that embedded icon at runtime so the icon still works after source files
# are moved into the Files subfolder.
$iconFile = $null
try {
    if (-not [string]::IsNullOrWhiteSpace([string]$script:AppDir)) {
        $candidateIcon = [System.IO.Path]::Combine([string]$script:AppDir, "app.ico")
        if (Test-Path -LiteralPath $candidateIcon -PathType Leaf) { $iconFile = $candidateIcon }
        if (-not $iconFile) {
            $filesIcon = [System.IO.Path]::Combine([string]$script:AppDir, "Files", "app.ico")
            if (Test-Path -LiteralPath $filesIcon -PathType Leaf) { $iconFile = $filesIcon }
        }
    }
    if ($iconFile) {
        $form.Icon = New-Object System.Drawing.Icon($iconFile)
    } else {
        $runningExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($runningExe -and [System.IO.Path]::GetExtension($runningExe) -ieq ".exe") {
            $embeddedIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($runningExe)
            if ($embeddedIcon) { $form.Icon = $embeddedIcon }
        }
    }
} catch {
    # Keep the application usable even if Windows cannot load the custom icon.
}
$form.ShowInTaskbar = $true
$form.Font = New-Object System.Drawing.Font("Segoe UI", 9)

$title = New-Object System.Windows.Forms.Label
$title.Text = "Steam Workshop Downloader"
$title.Font = New-Object System.Drawing.Font("Segoe UI", 16, [System.Drawing.FontStyle]::Bold)
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(20,18)
$form.Controls.Add($title)

$themeLabel = New-Object System.Windows.Forms.Label
$themeLabel.Text = "Тема:"
$themeLabel.Location = New-Object System.Drawing.Point(430,24)
$themeLabel.Size = New-Object System.Drawing.Size(45,22)
$themeLabel.Anchor = "Top,Right"
$themeLabel.Visible = $false
$form.Controls.Add($themeLabel)

$themeBox = New-Object System.Windows.Forms.ComboBox
$themeBox.Location = New-Object System.Drawing.Point(475,20)
$themeBox.Size = New-Object System.Drawing.Size(105,27)
$themeBox.DropDownStyle = "DropDownList"
[void]$themeBox.Items.Add("Тёмная")
[void]$themeBox.Items.Add("Светлая")
$themeBox.SelectedIndex = 0
$themeBox.Visible = $false
$form.Controls.Add($themeBox)

$languageBox = New-Object System.Windows.Forms.ComboBox
$languageBox.Location = New-Object System.Drawing.Point(590,20)
$languageBox.Size = New-Object System.Drawing.Size(145,27)
$languageBox.DropDownStyle = "DropDownList"
$script:LanguageNames = @("Русский","English","Deutsch","Français","Español","Português","Polski","Українська","Türkçe","简体中文","日本語","한국어")
foreach ($languageName in $script:LanguageNames) { [void]$languageBox.Items.Add($languageName) }
$languageBox.SelectedIndex = 0
$languageBox.Anchor = "Top,Right"
$form.Controls.Add($languageBox)



$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500
$timer.Add_Tick({
    if ($script:PreparationPending) {
        if (-not $script:PreparationJob -or $script:PreparationJob.State -in @("Failed","Stopped")) {
            $script:PreparationPending = $false
            $timer.Stop()
            $startButton.Enabled = $true
            $browseButton.Enabled = $true
            $statusLabel.Text = "Ошибка подготовки."
            [System.Windows.Forms.MessageBox]::Show("Фоновая подготовка завершилась с ошибкой. Открой журнал для подробностей.", "Steam Workshop Downloader", "OK", "Error") | Out-Null
            return
        }
        if ($script:PreparationJob.State -ne "Completed") { return }

        $prep = $null
        $prepReceiveErrors = @()
        try {
            $prepOutput = @(Receive-Job -Job $script:PreparationJob -ErrorAction SilentlyContinue -ErrorVariable prepReceiveErrors)
            if ($prepOutput.Count -gt 0) { $prep = $prepOutput[-1] }
        } catch {
            Add-Log "Ошибка чтения результата подготовки: $($_.Exception.Message)"
        }
        foreach ($jobError in @($prepReceiveErrors)) {
            if ($jobError) { Add-Log "Ошибка фоновой задачи: $($jobError.ToString())" }
        }
        Remove-Job -Job $script:PreparationJob -Force -ErrorAction SilentlyContinue
        $script:PreparationJob = $null
        $script:PreparationPending = $false

        if (-not $prep -or -not $prep.Success) {
            $timer.Stop()
            $startButton.Enabled = $true
            $browseButton.Enabled = $true
            $message = if ($prep -and $prep.Error) { [string]$prep.Error } else { "Не удалось получить результат фоновой подготовки." }
            $statusLabel.Text = "Ошибка подготовки."
            Add-Log "Ошибка подготовки: $message"
            [System.Windows.Forms.MessageBox]::Show($message, "Steam Workshop Downloader", "OK", "Error") | Out-Null
            return
        }

        $script:AppId = [string]$prep.AppId
        $script:DownloadTarget = [string]$prep.Target
        if ($prep.FolderName) { Add-Log "Папка игры: $($prep.FolderName)" }
        $script:SkippedCount = [int]$prep.Skipped
        Add-Log "Steam вернул элементов: $($prep.SourceCount); карточек модов: $($prep.DetailCount); в очереди: $(@($prep.Queue).Count); уже скачано: $($prep.Skipped)."
        if (@($prep.Ids).Count -eq 0) {
            $timer.Stop()
            $startButton.Enabled = $true
            $browseButton.Enabled = $true
            $statusLabel.Text = "Не найдены моды в коллекции."
            Add-Log "Ошибка: Steam не вернул ни одного Workshop ID."
            [System.Windows.Forms.MessageBox]::Show("Steam не вернул список модов из коллекции. Проверьте ссылку и общедоступность коллекции.", "Steam Workshop Downloader", "OK", "Error") | Out-Null
            return
        }
        $script:Queue = New-Object System.Collections.Queue
        foreach ($item in @($prep.Queue)) { $script:Queue.Enqueue(@{ Id=[string]$item; Attempt=1 }) }
        $script:Workers = @()
        for ($i=0; $i -lt $script:MaxWorkers; $i++) {
            $script:Workers += @{ Process=$null; FinalizeJob=$null; Item=""; Attempt=0; Log=""; Err=""; LastOut=[long]0; LastErr=[long]0; InstallRoot="" }
        }
        $progressBar.Style = "Blocks"
        $progressBar.Minimum = 0
        $progressBar.Maximum = [Math]::Max(1, @($prep.Ids).Count)
        $progressBar.Value = [Math]::Min($script:SkippedCount,$progressBar.Maximum)
        $progressText.Text = "$($script:SkippedCount) из $($progressBar.Maximum)"
        Add-Log "Игра AppID: $($script:AppId)"
        Add-Log "Элементов в коллекции: $($progressBar.Maximum)"
        Add-Log "Проверка целостности завершена в фоне. Пропущено: $($script:SkippedCount). В очереди: $($script:Queue.Count)."
        if ($script:Queue.Count -eq 0) { Finish-Download; return }
        Start-FreeWorkers
        return
    }

    for ($slot = 0; $slot -lt $script:MaxWorkers; $slot++) {
        $worker = $script:Workers[$slot]

        # Read only newly appended log bytes, and only while the journal is visible.
        if ($logBox.Visible -and $worker.Process) {
            foreach ($pair in @(@{ Path = $worker.Log; Offset = "LastOut"; Prefix = "Поток $($slot + 1): " },
                                @{ Path = $worker.Err; Offset = "LastErr"; Prefix = "Поток $($slot + 1) [ошибка]: " })) {
                if (Test-Path -LiteralPath $pair.Path) {
                    try {
                        $stream = [System.IO.File]::Open($pair.Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                        try {
                            $offset = [long]$worker[$pair.Offset]
                            if ($stream.Length -lt $offset) { $offset = 0 }
                            [void]$stream.Seek($offset, [System.IO.SeekOrigin]::Begin)
                            $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $true, 1024, $true)
                            while (($line = $reader.ReadLine()) -ne $null) {
                                if ($line.Trim()) { Add-Log ($pair.Prefix + $line) }
                            }
                            $worker[$pair.Offset] = $stream.Position
                            $reader.Dispose()
                        } finally { $stream.Dispose() }
                    } catch {}
                }
            }
        }

        if ($worker.Process -and $worker.Process.HasExited) {
            Start-FinalizeJob $slot $worker
            $worker.Process = $null
        }

        if ($worker.FinalizeJob) {
            if ($worker.FinalizeJob.State -in @("Completed", "Failed", "Stopped")) {
                $result = $null
                try { $result = Receive-Job -Job $worker.FinalizeJob -ErrorAction SilentlyContinue | Select-Object -Last 1 } catch {}
                Remove-Job -Job $worker.FinalizeJob -Force -ErrorAction SilentlyContinue
                $worker.FinalizeJob = $null

                if ($result -and $result.Success) {
                    $script:DownloadedCount++
                    if ($result.Raw) {
                        Add-Log "Мод $($result.Item) скачан. Папка mods отсутствует — файлы сохранены без распаковки в WorkshopItem_$($result.Item)."
                    } else {
                        Add-Log "Мод $($result.Item) сохранён, SHA-256 манифест создан."
                    }
                } else {
                    $item = [string]$worker.Item
                    $reason = if ($result -and $result.Error) { $result.Error } else { "ошибка фоновой обработки" }
                    Add-Log "Ошибка обработки мода ${item}: $reason"
                    if ($worker.Attempt -lt 3) {
                        $script:Queue.Enqueue(@{ Id = $item; Attempt = ($worker.Attempt + 1) })
                    } else {
                        $script:FailedIds.Add($item)
                    }
                }
                $worker.Item = ""
            }
        }
    }

    Start-FreeWorkers

    $done = $script:DownloadedCount + $script:SkippedCount + $script:FailedIds.Count
    $progressBar.Value = [Math]::Min($done, $progressBar.Maximum)
    $progressText.Text = "$done из $($progressBar.Maximum)"
    $statusLabel.Text = "Скачано $($script:DownloadedCount), пропущено $($script:SkippedCount), в очереди $($script:Queue.Count), ошибок $($script:FailedIds.Count)."

    $anyRunning = $false
    foreach ($worker in $script:Workers) {
        if ($worker.Process -or $worker.FinalizeJob) { $anyRunning = $true; break }
    }
    if (-not $anyRunning -and $script:Queue.Count -eq 0) {
        Finish-Download
    }
})

# Stable references used by UI callbacks.
$script:form = $form
$script:lab1 = $lab1
$script:lab2 = $lab2
$script:browseButton = $browseButton
$script:openFolderButton = $openFolderButton
$script:startButton = $startButton
$script:statusLabel = $statusLabel
$script:logToggleButton = $logToggleButton
$script:logBox = $logBox
$script:Language = "ru"

# Apply the selected theme to all main-window controls.
function Apply-MainTheme([string]$ThemeName) {
    $script:Theme = $ThemeName
    if ($ThemeName -eq "Светлая") {
        $back = [System.Drawing.Color]::FromArgb(245,247,250)
        $text = [System.Drawing.Color]::FromArgb(35,40,48)
        $field = [System.Drawing.Color]::White
        $button = [System.Drawing.Color]::FromArgb(225,231,239)
        $logBack = [System.Drawing.Color]::FromArgb(255,255,255)
        $logText = [System.Drawing.Color]::FromArgb(35,90,55)
        $border = [System.Drawing.Color]::FromArgb(190,200,212)
    } else {
        $back = [System.Drawing.Color]::FromArgb(24,27,33)
        $text = [System.Drawing.Color]::FromArgb(220,225,233)
        $field = [System.Drawing.Color]::FromArgb(38,42,50)
        $button = [System.Drawing.Color]::FromArgb(55,62,74)
        $logBack = [System.Drawing.Color]::FromArgb(15,18,23)
        $logText = [System.Drawing.Color]::FromArgb(190,220,195)
        $border = [System.Drawing.Color]::FromArgb(75,85,100)
    }

    $form.BackColor = $back
    $form.ForeColor = $text
    foreach ($control in $form.Controls) {
        if ($control -is [System.Windows.Forms.Label]) {
            $control.ForeColor = $text
            $control.BackColor = $back
        } elseif ($control -is [System.Windows.Forms.TextBox]) {
            $control.BackColor = $field
            $control.ForeColor = $text
            $control.BorderStyle = "FixedSingle"
        } elseif ($control -is [System.Windows.Forms.Button]) {
            $control.BackColor = $button
            $control.ForeColor = $text
            $control.FlatStyle = "Flat"
            $control.FlatAppearance.BorderColor = $border
        } elseif ($control -is [System.Windows.Forms.ComboBox]) {
            $control.BackColor = $field
            $control.ForeColor = $text
            $control.FlatStyle = "Flat"
        }
    }
    if ($logBox) {
        $logBox.BackColor = $logBack
        $logBox.ForeColor = $logText
    }
}


# Theme selector is placed directly below the language selector.
$themeLabel.Visible = $false
$themeBox.Location = New-Object System.Drawing.Point(590,52)
$themeBox.Size = New-Object System.Drawing.Size(145,27)
$themeBox.Anchor = "Top,Right"
$themeBox.Visible = $true

$modeLabel = New-Object System.Windows.Forms.Label
$modeLabel.Text = "Что скачать:"
$modeLabel.Location = New-Object System.Drawing.Point(22,70)
$modeLabel.AutoSize = $true
$form.Controls.Add($modeLabel)

$modeBox = New-Object System.Windows.Forms.ComboBox
$modeBox.Location = New-Object System.Drawing.Point(115,66)
$modeBox.Size = New-Object System.Drawing.Size(190,27)
$modeBox.DropDownStyle = "DropDownList"
[void]$modeBox.Items.Add("Коллекция")
[void]$modeBox.Items.Add("Отдельный мод")
$modeBox.SelectedIndex = 0
$form.Controls.Add($modeBox)

$lab1 = New-Object System.Windows.Forms.Label
$lab1.Text = "Ссылка на коллекцию Steam Workshop:"
$lab1.Location = New-Object System.Drawing.Point(22,105)
$lab1.AutoSize = $true
$form.Controls.Add($lab1)
$urlBox = New-Object System.Windows.Forms.TextBox
$urlBox.Location = New-Object System.Drawing.Point(22,128)
$urlBox.Size = New-Object System.Drawing.Size(695,26)
$urlBox.Anchor = "Top,Left,Right"
$urlBox.Text = ""
$form.Controls.Add($urlBox)

$modeBox.Add_SelectedIndexChanged({
    if ($script:UpdatingLanguage) { return }
    if ($modeBox.SelectedIndex -eq 1) {
        if ($script:SettingsButtonControl -is [System.Windows.Forms.Control]) { $script:SettingsButtonControl.Visible = $false }
        if ($script:ThreadSummaryControl -is [System.Windows.Forms.Control]) {
            $script:ThreadSummaryControl.Text = (Get-UiText "Threads") + " 1"
            $script:ThreadSummaryControl.Visible = $true
        }
    } else {
        if ($script:SettingsButtonControl -is [System.Windows.Forms.Control]) { $script:SettingsButtonControl.Visible = $true }
        if ($script:ThreadSummaryControl -is [System.Windows.Forms.Control]) {
            $script:ThreadSummaryControl.Text = (Get-UiText "Threads") + " $($script:SelectedThreads)"
            $script:ThreadSummaryControl.Visible = $true
        }
    }
    if (Get-Command Update-LocalizedUi -ErrorAction SilentlyContinue) { Update-LocalizedUi }
})

$lab2 = New-Object System.Windows.Forms.Label
$lab2.Text = "Папка для скачивания:"
$lab2.Location = New-Object System.Drawing.Point(22,172)
$lab2.AutoSize = $true
$form.Controls.Add($lab2)
$destBox = New-Object System.Windows.Forms.TextBox
$destBox.Location = New-Object System.Drawing.Point(22,195)
$destBox.Size = New-Object System.Drawing.Size(455,26)
$destBox.Anchor = "Top,Left,Right"
$destBox.Text = Get-SwdDefaultDownloadFolder
$form.Controls.Add($destBox)
$browseButton = New-Object System.Windows.Forms.Button
$browseButton.Text = "Выбрать…"
$browseButton.Location = New-Object System.Drawing.Point(490,193)
$browseButton.Size = New-Object System.Drawing.Size(100,29)
$browseButton.Anchor = "Top,Right"
$form.Controls.Add($browseButton)
$browseButton.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.SelectedPath = $destBox.Text
    if ($dlg.ShowDialog() -eq "OK") { $destBox.Text = $dlg.SelectedPath }
})

$openFolderButton = New-Object System.Windows.Forms.Button
$openFolderButton.Text = "Открыть папку"
$openFolderButton.Location = New-Object System.Drawing.Point(600,193)
$openFolderButton.Size = New-Object System.Drawing.Size(117,29)
$openFolderButton.Anchor = "Top,Right"
$form.Controls.Add($openFolderButton)
$openFolderButton.Add_Click({
    $folder = $destBox.Text.Trim()
    if (-not $folder) {
        [System.Windows.Forms.MessageBox]::Show("Сначала укажи папку для скачивания.", "Steam Workshop Downloader", "OK", "Information") | Out-Null
        return
    }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        [System.Windows.Forms.MessageBox]::Show("Папка ещё не создана. Сначала выбери или создай её.", "Steam Workshop Downloader", "OK", "Information") | Out-Null
        return
    }
    Start-Process -FilePath "explorer.exe" -ArgumentList @("`"$folder`"")
})

$startButton = New-Object System.Windows.Forms.Button
$startButton.Text = "Скачать сборку"
$startButton.Location = New-Object System.Drawing.Point(22,245)
$startButton.Size = New-Object System.Drawing.Size(155,38)
$form.Controls.Add($startButton)
$startButton.Add_Click({ Start-Download })

$settingsButton = New-Object System.Windows.Forms.Button
$settingsButton.Text = "Настройки"
$settingsButton.Location = New-Object System.Drawing.Point(190,245)
$settingsButton.Size = New-Object System.Drawing.Size(115,38)
$form.Controls.Add($settingsButton)
$settingsButton.Add_Click({
    $settings = New-Object System.Windows.Forms.Form
    $settings.Text = (Get-UiText "Settings")
    $settings.Size = New-Object System.Drawing.Size(340,190)
    $settings.FormBorderStyle = "FixedDialog"
    $settings.StartPosition = "CenterParent"
    $settings.MaximizeBox = $false
    $settings.MinimizeBox = $false
    $settings.Font = New-Object System.Drawing.Font("Segoe UI", 9)

    $label = New-Object System.Windows.Forms.Label
    $label.Text = Get-UiText "ThreadCount"
    $label.Location = New-Object System.Drawing.Point(18,20)
    $label.AutoSize = $true
    $settings.Controls.Add($label)

    $choice = New-Object System.Windows.Forms.ComboBox
    $choice.Location = New-Object System.Drawing.Point(20,50)
    $choice.Size = New-Object System.Drawing.Size(280,27)
    $choice.DropDownStyle = "DropDownList"
    for ($n=1; $n -le 12; $n++) { [void]$choice.Items.Add("$n") }
    $choice.SelectedItem = [string]$script:SelectedThreads
    $settings.Controls.Add($choice)

    $save = New-Object System.Windows.Forms.Button
    $save.Text = Get-UiText "Save"
    $save.Location = New-Object System.Drawing.Point(20,95)
    $save.Size = New-Object System.Drawing.Size(110,32)
    $save.Add_Click({
        $script:SelectedThreads = [int]$choice.SelectedItem
        $settings.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $settings.Close()
    })
    $settings.Controls.Add($save)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = Get-UiText "Cancel"
    $cancel.Location = New-Object System.Drawing.Point(145,95)
    $cancel.Size = New-Object System.Drawing.Size(110,32)
    $cancel.Add_Click({ $settings.Close() })
    $settings.Controls.Add($cancel)

    # Match the settings dialog to the currently selected application theme.
    if ($script:Theme -eq "Светлая") {
        $settings.BackColor = [System.Drawing.Color]::FromArgb(245,247,250)
        $settings.ForeColor = [System.Drawing.Color]::FromArgb(35,40,48)
        foreach ($c in $settings.Controls) {
            if ($c -is [System.Windows.Forms.Label]) { $c.ForeColor = [System.Drawing.Color]::FromArgb(35,40,48); $c.BackColor = $settings.BackColor }
            elseif ($c -is [System.Windows.Forms.Button]) { $c.BackColor = [System.Drawing.Color]::FromArgb(225,231,239); $c.ForeColor = [System.Drawing.Color]::FromArgb(25,31,40); $c.FlatStyle = "Flat" }
            elseif ($c -is [System.Windows.Forms.ComboBox]) { $c.BackColor = [System.Drawing.Color]::White; $c.ForeColor = [System.Drawing.Color]::FromArgb(35,40,48) }
        }
    } else {
        $settings.BackColor = [System.Drawing.Color]::FromArgb(24,27,33)
        $settings.ForeColor = [System.Drawing.Color]::White
        foreach ($c in $settings.Controls) {
            if ($c -is [System.Windows.Forms.Label]) { $c.ForeColor = [System.Drawing.Color]::White; $c.BackColor = $settings.BackColor }
            elseif ($c -is [System.Windows.Forms.Button]) { $c.BackColor = [System.Drawing.Color]::FromArgb(55,62,74); $c.ForeColor = [System.Drawing.Color]::White; $c.FlatStyle = "Flat" }
            elseif ($c -is [System.Windows.Forms.ComboBox]) { $c.BackColor = [System.Drawing.Color]::FromArgb(38,42,50); $c.ForeColor = [System.Drawing.Color]::White }
        }
    }
    [void]$settings.ShowDialog($form)
    $threadSummary.Text = "Потоки: $($script:SelectedThreads)"
})

$threadSummary = New-Object System.Windows.Forms.Label
$threadSummary.Text = "Потоки: $($script:SelectedThreads)"
$threadSummary.Location = New-Object System.Drawing.Point(325,253)
$threadSummary.Size = New-Object System.Drawing.Size(150,22)
$form.Controls.Add($threadSummary)

# Register the real controls only after both have been created.
$script:SettingsButtonControl = $settingsButton
$script:ThreadSummaryControl = $threadSummary
if ($modeBox.SelectedIndex -eq 1) {
    $settingsButton.Visible = $false
    $threadSummary.Text = "Потоки: 1"
} else {
    $settingsButton.Visible = $true
    $threadSummary.Text = "Потоки: $($script:SelectedThreads)"
}

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = "Готово. Вставь ссылку и выбери папку."
$statusLabel.Location = New-Object System.Drawing.Point(22,305)
$statusLabel.Size = New-Object System.Drawing.Size(690,25)
$form.Controls.Add($statusLabel)

$progressText = New-Object System.Windows.Forms.Label
$progressText.Text = "0 из 0"
$progressText.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
$progressText.Location = New-Object System.Drawing.Point(22,340)
$progressText.Size = New-Object System.Drawing.Size(180,28)
$form.Controls.Add($progressText)

$progressBar = New-Object System.Windows.Forms.ProgressBar
$progressBar.Location = New-Object System.Drawing.Point(22,375)
$progressBar.Size = New-Object System.Drawing.Size(695,20)
$progressBar.Anchor = "Top,Left,Right"
$form.Controls.Add($progressBar)

$logToggleButton = New-Object System.Windows.Forms.Button
$logToggleButton.Text = "Показать журнал"
$logToggleButton.Location = New-Object System.Drawing.Point(565,335)
$logToggleButton.Size = New-Object System.Drawing.Size(152,32)
$logToggleButton.Anchor = "Top,Right"
$form.Controls.Add($logToggleButton)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Location = New-Object System.Drawing.Point(22,410)
$logBox.Size = New-Object System.Drawing.Size(695,45)
$logBox.Anchor = "Top,Bottom,Left,Right"
$logBox.Multiline = $true
$logBox.ScrollBars = "Vertical"
$logBox.ReadOnly = $true
$logBox.Font = New-Object System.Drawing.Font("Consolas", 8)
$logBox.Visible = $false
$form.Controls.Add($logBox)

# Keep the controls in script scope so the WinForms click handler always updates
# the visible button caption as well as the journal panel.
$script:LogToggleButton = $logToggleButton
$script:LogTextBox = $logBox
$logToggleButton.Tag = $logBox
$logToggleButton.add_Click([System.EventHandler]{
    param($sender, $eventArgs)
    $journal = [System.Windows.Forms.TextBox]$sender.Tag
    if ($null -eq $journal -or $journal.IsDisposed) { return }
    $journal.Visible = -not $journal.Visible
    if ($journal.Visible) {
        $sender.Text = "Скрыть журнал"
        $journal.BringToFront()
    } else {
        $sender.Text = "Показать журнал"
    }
})

$script:lab1 = $lab1
$script:lab2 = $lab2
$script:browseButton = $browseButton
$script:openFolderButton = $openFolderButton
$script:startButton = $startButton
$script:logToggleButton = $logToggleButton
$script:statusLabel = $statusLabel
$script:threadSummary = $threadSummary
$script:themeBox = $themeBox

# Built-in interface translations. Languages are selected locally; no network translation service is used.
$script:Language = "ru"
$script:LanguageIndex = 0
$script:UiText = @{
    AppTitle = @("Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader","Steam Workshop Downloader")
    Theme = @("Тема:","Theme:","Design:","Thème :","Tema:","Tema:","Motyw:","Тема:","Tema:","主题：","テーマ：","테마:")
    DarkTheme = @("Тёмная","Dark","Dunkel","Sombre","Oscuro","Escuro","Ciemny","Темна","Koyu","深色","ダーク","어두운")
    LightTheme = @("Светлая","Light","Hell","Clair","Claro","Claro","Jasny","Світла","Açık","浅色","ライト","밝은")
    CollectionMode = @("Коллекция","Collection","Sammlung","Collection","Colección","Coleção","Kolekcja","Колекція","Koleksiyon","合集","コレクション","컬렉션")
    ModMode = @("Отдельный мод","Single mod","Einzelner Mod","Mod unique","Mod individual","Mod individual","Pojedynczy mod","Окремий мод","Tek mod","单个模组","単一Mod","개별 모드")
    WhatDownload = @("Что скачать:","Download:","Was herunterladen:","À télécharger :","Descargar:","Baixar:","Co pobrać:","Що завантажити:","Ne indirilsin:","下载内容：","ダウンロード：","다운로드:")
    CollectionLink = @("Ссылка на коллекцию Steam Workshop:","Steam Workshop collection URL:","Steam-Workshop-Sammlungslink:","Lien de collection Steam Workshop :","Enlace de colección de Steam Workshop:","Link da coleção Steam Workshop:","Link do kolekcji Steam Workshop:","Посилання на колекцію Steam Workshop:","Steam Workshop koleksiyon bağlantısı:","Steam 创意工坊合集链接：","Steam WorkshopコレクションURL：","Steam 창작마당 컬렉션 링크:")
    ModLink = @("Ссылка на отдельный мод Steam Workshop:","Steam Workshop item URL:","Steam-Workshop-Mod-Link:","Lien du mod Steam Workshop :","Enlace del mod de Steam Workshop:","Link do mod Steam Workshop:","Link do moda Steam Workshop:","Посилання на окремий мод Steam Workshop:","Steam Workshop mod bağlantısı:","Steam 创意工坊模组链接：","Steam WorkshopアイテムURL：","Steam 창작마당 모드 링크:")
    Folder = @("Папка для скачивания:","Download folder:","Download-Ordner:","Dossier de téléchargement :","Carpeta de descarga:","Pasta de download:","Folder pobierania:","Папка для завантаження:","İndirme klasörü:","下载文件夹：","ダウンロードフォルダー：","다운로드 폴더:")
    Browse = @("Выбрать…","Browse…","Durchsuchen…","Parcourir…","Examinar…","Procurar…","Przeglądaj…","Огляд…","Gözat…","浏览…","参照…","찾아보기…")
    OpenFolder = @("Открыть папку","Open folder","Ordner öffnen","Ouvrir le dossier","Abrir carpeta","Abrir pasta","Otwórz folder","Відкрити папку","Klasörü aç","打开文件夹","フォルダーを開く","폴더 열기")
    DownloadCollection = @("Скачать сборку","Download collection","Sammlung laden","Télécharger la collection","Descargar colección","Baixar coleção","Pobierz kolekcję","Завантажити колекцію","Koleksiyonu indir","下载合集","コレクションをダウンロード","컬렉션 다운로드")
    DownloadMod = @("Скачать мод","Download mod","Mod herunterladen","Télécharger le mod","Descargar mod","Baixar mod","Pobierz mod","Завантажити мод","Modu indir","下载模组","Modをダウンロード","모드 다운로드")
    Settings = @("Настройки","Settings","Einstellungen","Paramètres","Configuración","Configurações","Ustawienia","Налаштування","Ayarlar","设置","設定","설정")
    Threads = @("Потоки:","Threads:","Threads:","Threads :","Hilos:","Threads:","Wątki:","Потоки:","İş parçacığı:","线程：","スレッド：","스레드:")
    Ready = @("Готово. Вставь ссылку и выбери папку.","Ready. Paste a link and choose a folder.","Bereit. Link einfügen und Ordner auswählen.","Prêt. Collez un lien et choisissez un dossier.","Listo. Pega un enlace y elige una carpeta.","Pronto. Cole um link e escolha uma pasta.","Gotowe. Wklej link i wybierz folder.","Готово. Вставте посилання та виберіть папку.","Hazır. Bağlantıyı yapıştırıp klasör seçin.","就绪。粘贴链接并选择文件夹。","準備完了。リンクを貼り付けてフォルダーを選択してください。","준비 완료. 링크를 붙여넣고 폴더를 선택하세요.")
    ShowLog = @("Показать журнал","Show log","Protokoll anzeigen","Afficher le journal","Mostrar registro","Mostrar log","Pokaż dziennik","Показати журнал","Günlüğü göster","显示日志","ログを表示","로그 표시")
    HideLog = @("Скрыть журнал","Hide log","Protokoll ausblenden","Masquer le journal","Ocultar registro","Ocultar log","Ukryj dziennik","Приховати журнал","Günlüğü gizle","隐藏日志","ログを非表示","로그 숨기기")
    Save = @("Сохранить","Save","Speichern","Enregistrer","Guardar","Salvar","Zapisz","Зберегти","Kaydet","保存","保存","저장")
    Cancel = @("Отмена","Cancel","Abbrechen","Annuler","Cancelar","Cancelar","Anuluj","Скасувати","İptal","取消","キャンセル","취소")
    ThreadCount = @("Количество одновременных потоков:","Number of simultaneous threads:","Anzahl gleichzeitiger Threads:","Nombre de threads simultanés :","Número de hilos simultáneos:","Número de threads simultâneas:","Liczba równoczesnych wątków:","Кількість одночасних потоків:","Eşzamanlı iş parçacığı sayısı:","并发线程数：","同時スレッド数：","동시 스레드 수:")
}
function Get-UiText([string]$Key) {
    if ($script:UiText.ContainsKey($Key)) { return [string]$script:UiText[$Key][$script:LanguageIndex] }
    return $Key
}
function Update-LocalizedUi {
    $script:UpdatingLanguage = $true
    $form.Text = (Get-UiText "AppTitle") + " v10.0"
    $themeLabel.Text = Get-UiText "Theme"
    $currentThemeIndex = [Math]::Max(0,$themeBox.SelectedIndex)
    $themeBox.Items.Clear()
    [void]$themeBox.Items.Add((Get-UiText "DarkTheme"))
    [void]$themeBox.Items.Add((Get-UiText "LightTheme"))
    $themeBox.SelectedIndex = $currentThemeIndex
    $modeLabel.Text = Get-UiText "WhatDownload"
    $currentMode = $modeBox.SelectedIndex
    $modeBox.Items.Clear()
    [void]$modeBox.Items.Add((Get-UiText "CollectionMode"))
    [void]$modeBox.Items.Add((Get-UiText "ModMode"))
    $modeBox.SelectedIndex = [Math]::Max(0,$currentMode)
    $lab1.Text = if ($modeBox.SelectedIndex -eq 1) { Get-UiText "ModLink" } else { Get-UiText "CollectionLink" }
    $lab2.Text = Get-UiText "Folder"
    $browseButton.Text = Get-UiText "Browse"
    $openFolderButton.Text = Get-UiText "OpenFolder"
    $startButton.Text = if ($modeBox.SelectedIndex -eq 1) { Get-UiText "DownloadMod" } else { Get-UiText "DownloadCollection" }
    $settingsButton.Text = Get-UiText "Settings"
    $logToggleButton.Text = if ($logBox.Visible) { Get-UiText "HideLog" } else { Get-UiText "ShowLog" }
    if ($modeBox.SelectedIndex -eq 1) { $threadSummary.Text = (Get-UiText "Threads") + " 1" }
    else { $threadSummary.Text = (Get-UiText "Threads") + " $($script:SelectedThreads)" }
    if (-not $script:PreparationPending -and -not $script:DownloadRunning) { $statusLabel.Text = Get-UiText "Ready" }
    $script:UpdatingLanguage = $false
}
$languageBox.Add_SelectedIndexChanged({
    $script:LanguageIndex = [int]$languageBox.SelectedIndex
    Update-LocalizedUi
})

# Apply the selected theme to all main-window controls.
function Apply-MainTheme([string]$ThemeName) {
    $script:Theme = $ThemeName
    if ($ThemeName -eq "Светлая") {
        $back = [System.Drawing.Color]::FromArgb(245,247,250)
        $text = [System.Drawing.Color]::FromArgb(35,40,48)
        $field = [System.Drawing.Color]::White
        $button = [System.Drawing.Color]::FromArgb(225,231,239)
        $logBack = [System.Drawing.Color]::FromArgb(255,255,255)
        $logText = [System.Drawing.Color]::FromArgb(35,90,55)
        $border = [System.Drawing.Color]::FromArgb(190,200,212)
    } else {
        $back = [System.Drawing.Color]::FromArgb(24,27,33)
        $text = [System.Drawing.Color]::FromArgb(220,225,233)
        $field = [System.Drawing.Color]::FromArgb(38,42,50)
        $button = [System.Drawing.Color]::FromArgb(55,62,74)
        $logBack = [System.Drawing.Color]::FromArgb(15,18,23)
        $logText = [System.Drawing.Color]::FromArgb(190,220,195)
        $border = [System.Drawing.Color]::FromArgb(75,85,100)
    }

    $form.BackColor = $back
    $form.ForeColor = $text
    foreach ($control in $form.Controls) {
        if ($control -is [System.Windows.Forms.Label]) {
            $control.ForeColor = $text
            $control.BackColor = $back
        } elseif ($control -is [System.Windows.Forms.TextBox]) {
            $control.BackColor = $field
            $control.ForeColor = $text
            $control.BorderStyle = "FixedSingle"
        } elseif ($control -is [System.Windows.Forms.Button]) {
            $control.BackColor = $button
            $control.ForeColor = $text
            $control.FlatStyle = "Flat"
            $control.FlatAppearance.BorderColor = $border
        } elseif ($control -is [System.Windows.Forms.ComboBox]) {
            $control.BackColor = $field
            $control.ForeColor = $text
            $control.FlatStyle = "Flat"
        }
    }
    if ($logBox) {
        $logBox.BackColor = $logBack
        $logBox.ForeColor = $logText
    }
}

$themeBox.Add_SelectedIndexChanged({
    if ($script:UpdatingLanguage) { return }
    if ($themeBox.SelectedIndex -eq 1) { Apply-MainTheme "Светлая" }
    else { Apply-MainTheme "Тёмная" }
})

Apply-MainTheme "Тёмная"
$script:LanguageIndex = 0
Update-LocalizedUi
$themeBox.SelectedIndex = 0

[void]$form.ShowDialog()
