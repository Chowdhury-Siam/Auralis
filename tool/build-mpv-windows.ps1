# Use the same Windows libmpv archive as the pinned Flutter media-kit package.
param([Parameter(Mandatory)][string] $Destination)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$Destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$Root = Join-Path ([IO.Path]::GetTempPath()) "auralis-mpv-$([Guid]::NewGuid())"
New-Item -ItemType Directory -Path $Root | Out-Null
try {
    $Archive = Join-Path $Root 'mpv.7z'
    curl.exe --fail --location --retry 3 --output "$Archive" 'https://github.com/media-kit/libmpv-win32-video-build/releases/download/2023-09-24/mpv-dev-x86_64-20230924-git-652a1dd.7z'
    if ((Get-FileHash -LiteralPath $Archive -Algorithm MD5).Hash -ne 'a832ef24b3a6ff97cd2560b5b9d04cd8') {
        throw 'The Windows libmpv archive did not match the pinned media-kit checksum.'
    }
    & 7z x "-o$Root" "$Archive"
    $Library = @(Get-ChildItem -LiteralPath $Root -Filter 'libmpv-2.dll' -Recurse -File)
    if ($Library.Count -ne 1) { throw 'Expected one libmpv-2.dll in the pinned archive.' }
    Copy-Item -LiteralPath $Library[0].FullName -Destination $Destination
} finally {
    Remove-Item -LiteralPath $Root -Recurse -Force
}
