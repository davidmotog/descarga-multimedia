param($Url, $Folder, $LogFile, $Mode, $AllowInstall, $ResultFile, $AppFolder, $ToolsFolder)

function Write-Log {
    param([string]$Text = "")
    $Text | Out-File -LiteralPath $LogFile -Encoding utf8 -Append
}

function Refresh-Path {
    $paths = foreach ($scope in @("Process", "User", "Machine")) {
        [Environment]::GetEnvironmentVariable("Path", $scope) -split ";" | Where-Object { $_ }
    }
    $env:Path = ($paths | Select-Object -Unique) -join ";"
}

function Invoke-LoggedProcess {
    param(
        [string]$FilePath,
        [string[]]$Arguments
    )

    Write-Log ("Ejecutando: {0} {1}" -f $FilePath, ($Arguments -join " "))
    Write-Log ""

    & $FilePath @Arguments *>&1 |
        ForEach-Object {
            Write-Log $_.ToString()
        }

    return $LASTEXITCODE
}

function Find-Application {
    param([string]$Name)
    $found = Get-Command "$Name.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
}

function Find-Dependency {
    param([string]$Name)
    foreach ($candidate in @((Join-Path $AppFolder "$Name.exe"), (Join-Path $ToolsFolder "$Name\$Name.exe"))) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    Find-Application $Name
}

function Install-PortableDependency {
    param([string]$Name, [switch]$Update)
    $ErrorActionPreference = "Stop"
    $ProgressPreference = "SilentlyContinue"
    $executables = @("$Name.exe")
    switch ($Name) {
        "yt-dlp" { $repository = "yt-dlp/yt-dlp"; $pattern = '^yt-dlp\.exe$' }
        "ffmpeg" {
            $repository = "GyanD/codexffmpeg"
            $pattern = '^ffmpeg-[\w.-]+-essentials_build\.zip$'
            $executables += "ffprobe.exe"
        }
        "deno" { $repository = "denoland/deno"; $pattern = '^deno-x86_64-pc-windows-msvc\.zip$' }
        default { throw "Herramienta desconocida." }
    }

    $request = @{ UseBasicParsing = $true; UserAgent = "DescargaMultimedia"; TimeoutSec = 30 }
    Write-Log ("Consultando las publicaciones de " + $repository)
    $release = Invoke-RestMethod @request -Uri "https://api.github.com/repos/$repository/releases/latest"
    $assets = @($release.assets | Where-Object { $_.name -match $pattern })
    if ($assets.Count -ne 1 -or $assets[0].digest -notmatch '^sha256:([a-f0-9]{64})$') {
        throw "La publicación no ofrece un archivo con SHA-256."
    }
    $asset = $assets[0]
    $hash = $Matches[1]
    if (-not ([string]$asset.browser_download_url).StartsWith("https://github.com/$repository/releases/download/", [StringComparison]::Ordinal)) {
        throw "La publicación indica una dirección de descarga inesperada."
    }

    $tools = [IO.Path]::GetFullPath($ToolsFolder)
    $target = Join-Path $tools $Name
    $binary = Join-Path $target "$Name.exe"
    if ((Test-Path -LiteralPath $binary -PathType Leaf) -and
        (-not $Update -or (Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash -eq $hash)) {
        return $binary
    }
    $staging = Join-Path $tools ("instalacion-" + [Guid]::NewGuid().ToString("N"))
    $ready = Join-Path $staging "ejecutables"
    [void][IO.Directory]::CreateDirectory($ready)
    try {
        $download = Join-Path $staging $asset.name
        Write-Log ("Descargando {0} {1}..." -f $Name, $release.tag_name)
        $request.TimeoutSec = 300
        Invoke-WebRequest @request -Uri $asset.browser_download_url -OutFile $download
        if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ne $hash) {
            throw "La suma SHA-256 del archivo descargado no coincide."
        }

        if ($asset.name.EndsWith(".zip", [StringComparison]::OrdinalIgnoreCase)) {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [IO.Compression.ZipFile]::OpenRead($download)
            try {
                foreach ($file in $executables) {
                    $entries = @($zip.Entries | Where-Object { $_.Name -eq $file })
                    if ($entries.Count -ne 1) { throw "El paquete no contiene un único $file." }
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0], (Join-Path $ready $file))
                }
            } finally { $zip.Dispose() }
        } else {
            [IO.File]::Move($download, (Join-Path $ready "$Name.exe"))
        }

        if ($Update -and (Test-Path -LiteralPath $binary -PathType Leaf)) {
            [IO.File]::Replace((Join-Path $ready "$Name.exe"), $binary, [NullString]::Value)
        } else {
            try { [IO.Directory]::Move($ready, $target) }
            catch [IO.IOException] {
                if (-not (Test-Path -LiteralPath $binary -PathType Leaf)) { throw }
            }
        }
        Write-Log ("Disponible: " + $binary)
        return $binary
    } finally {
        if ([IO.Path]::GetDirectoryName($staging) -eq $tools -and
            [IO.Path]::GetFileName($staging) -match '^instalacion-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Ensure-Dependency {
    param([string]$Name, [string]$PackageId)
    $path = Find-Dependency $Name
    if ($path) {
        Write-Log ("Disponible: " + $path)
        return $path
    }
    if (-not $AllowInstall) {
        Write-Log ("Falta {0}. Marca «Permitir instalar herramientas automáticamente» o coloca el ejecutable junto a Descarga Multimedia." -f $Name)
        return
    }

    $winget = Find-Application "winget"
    if ($winget) {
        $installArgs = @("install", "--id", $PackageId, "--exact", "--source", "winget",
            "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity")
        $code = Invoke-LoggedProcess -FilePath $winget -Arguments $installArgs
        Refresh-Path
        $path = Find-Dependency $Name
        if ($path) { return $path }
        Write-Log ("No se encuentra {0} tras ejecutar WinGet (código {1})." -f $Name, $code)
    }
    if ($env:PROCESSOR_ARCHITECTURE -ne "AMD64" -and $env:PROCESSOR_ARCHITEW6432 -ne "AMD64") {
        Write-Log ("ERROR: Falta {0}. La instalación portátil es para Windows x64. Coloca un ejecutable compatible junto a Descarga Multimedia." -f $Name)
        return
    }
    if (-not $winget) { Write-Log "WinGet no está disponible. Se usará la instalación portátil para este usuario." }
    try { Install-PortableDependency $Name }
    catch { Write-Log ("ERROR: No se pudo instalar {0}. {1}" -f $Name, $_.Exception.Message) }
}

$outputTemplate = "%(title).140B [%(id)s].%(ext)s"

Write-Log "----------------------------------------"
Write-Log ("Fecha: {0}" -f (Get-Date))
Write-Log ("URL: {0}" -f $Url)
Write-Log ("Salida: {0}" -f $outputTemplate)
Write-Log ("Modo: {0}" -f $Mode)
Write-Log "----------------------------------------"
Write-Log ""

Refresh-Path
$ytDlp = Ensure-Dependency "yt-dlp" "yt-dlp.yt-dlp"
if (-not $ytDlp) { return }
$ffmpeg = Ensure-Dependency "ffmpeg" "Gyan.FFmpeg"
if (-not $ffmpeg) { return }
$deno = $null
if (([uri]$Url).Host -match '(^|\.)(youtube\.com|youtu\.be|youtube-nocookie\.com)$') {
    $deno = Ensure-Dependency "deno" "DenoLand.Deno"
    if (-not $deno) { return }
}

$ytArgs = @("--newline", "--no-playlist", "--windows-filenames", "--no-overwrites",
    "--ffmpeg-location", ([IO.Path]::GetDirectoryName($ffmpeg)), "-P", $Folder, "-o", $outputTemplate)
if ($deno) { $ytArgs += @("--js-runtimes", ("deno:" + $deno)) }
if ($Mode -eq "mp3") {
    $ytArgs += @("-x", "--audio-format", "mp3", "--audio-quality", "0")
} else {
    $ytArgs += @("-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/best",
        "--merge-output-format", "mp4", "--recode-video", "mp4")
}

$ytArgs += @("--no-simulate", "--progress", "--progress-template", "download:DM_PROGRESS %(progress._percent_str)s",
    "--print", "post_process:DM_CONVERT %(ext)s", "--print-to-file", "after_move:filepath", $ResultFile,
    "--encoding", ("cp" + [Console]::OutputEncoding.CodePage), "--", $Url)
$version = & $ytDlp --version
Write-Log ("Versión de yt-dlp: " + $version)
$exitCode = Invoke-LoggedProcess -FilePath $ytDlp -Arguments $ytArgs
if ($exitCode -ne 0 -and (Select-String -LiteralPath $LogFile -Pattern '^(ERROR|WARNING):.*\bHTTP Error 403\b' -Quiet)) {
    Write-Log "El servidor ha rechazado la descarga (HTTP 403)."
    $winget = Find-Application "winget"
    $managed = Join-Path $ToolsFolder "yt-dlp\yt-dlp.exe"
    $updated = $null
    if ($AllowInstall -and $ytDlp -eq $managed) {
        try { $updated = Install-PortableDependency "yt-dlp" -Update }
        catch { Write-Log ("No se pudo actualizar yt-dlp. " + $_.Exception.Message) }
    } elseif ($AllowInstall -and $winget) {
        Write-Log "Buscando una actualización de yt-dlp con WinGet..."
        $upgradeArgs = @("upgrade", "--id", "yt-dlp.yt-dlp", "--exact", "--source", "winget",
            "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity")
        $upgradeCode = Invoke-LoggedProcess -FilePath $winget -Arguments $upgradeArgs
        Refresh-Path
        $updated = Find-Dependency "yt-dlp"
        if (-not $updated) { Write-Log ("No se encuentra yt-dlp tras ejecutar WinGet (código {0})." -f $upgradeCode) }
    } elseif (-not $AllowInstall -and ($winget -or $ytDlp -eq $managed)) {
        Write-Log "Marca la casilla de instalación automática y vuelve a pulsar Descargar para permitir que se actualice yt-dlp si se repite el 403."
    } else {
        Write-Log "Actualiza yt-dlp con el mismo método que usaste para instalarlo y vuelve a intentar la descarga."
    }
    if ($updated) {
        $currentVersion = & $updated --version
        if ($LASTEXITCODE -eq 0 -and $currentVersion -and $currentVersion -ne $version) {
            Write-Log ("yt-dlp actualizado a {0}. Reintentando la descarga..." -f $currentVersion)
            $exitCode = Invoke-LoggedProcess -FilePath $updated -Arguments $ytArgs
        } else {
            Write-Log ("Sigue activa la versión {0} de yt-dlp." -f $version)
        }
    }
}
Write-Log ""

if ($exitCode -eq 0) {
    if ($Mode -eq "mp3") {
        Write-Log "FINALIZADO: MP3 disponible en la carpeta de salida."
    }
    elseif ($Mode -eq "mp4") {
        Write-Log "FINALIZADO: MP4 disponible en la carpeta de salida."
    }
} else {
    Write-Log ("ERROR: yt-dlp terminó con código {0}." -f $exitCode)
}
