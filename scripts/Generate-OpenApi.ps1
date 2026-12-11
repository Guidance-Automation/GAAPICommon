param(
    [string]$ProtocPath,
    [string]$StandardImportsPath,
    [string]$CommonProtosPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $PSBoundParameters.Count) {
    & dotnet msbuild (Join-Path $repoRoot 'src/GAAPICommon.csproj') -restore -target:GenerateOpenApiDocuments
    if ($LASTEXITCODE -ne 0) {
        throw "OpenAPI generation failed with exit code $LASTEXITCODE."
    }
    return
}

$protoPath = Join-Path $repoRoot 'src/Protos'
$outputPath = Join-Path $repoRoot 'src/OpenApi'
$generatorVersion = '2.29.0'
$toolPath = Join-Path $repoRoot "artifacts/tools/openapi/$generatorVersion"

$os = if ($IsWindows) { 'windows' } elseif ($IsLinux) { 'linux' } elseif ($IsMacOS) { 'darwin' }
$cpu = switch ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture) {
    X64 { 'x86_64' }
    Arm64 { 'arm64' }
}
$platform = "$os-$cpu"
$hashes = @{
    'darwin-arm64'    = 'bdc3642f30803bd3b9c3bdf91271a9fa969a6ae3acb0418a686368224a983f56'
    'darwin-x86_64'   = '0818088550f57b20a5e60361412c2eccae6cb688d8e7064e35fda8eb62208fad'
    'linux-arm64'     = 'e51a21dd2b3487dcc904292f37f40b06ff37f67c39b4ebe7655b7a60a11f1056'
    'linux-x86_64'    = '804794a445ae57914b58df059cb9cf96a9f2baf25501f0039b6dd5fbca260b0a'
    'windows-arm64'   = '92ef6d562c13fba3ce45e68b34b0655c4649d3442889f9ae74b271ccd6bfd18d'
    'windows-x86_64'  = 'cce39f2a9adf922b132fca2dc11d0ce2bda0b2956e42090605cd9dbe1c2a42bc'
}
if (-not $hashes.ContainsKey($platform)) {
    throw "No OpenAPI generator binary is available for $([System.Runtime.InteropServices.RuntimeInformation]::OSDescription) ($([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture))."
}
if (-not $ProtocPath -or -not (Test-Path -LiteralPath $ProtocPath -PathType Leaf)) {
    throw "Grpc.Tools did not resolve an available protoc executable ('$ProtocPath'). Set PROTOBUF_PROTOC to the path of a compatible protoc executable."
}

$pluginName = "protoc-gen-openapiv2-v$generatorVersion-$platform"
if ($IsWindows) {
    $pluginName += '.exe'
}
$pluginPath = Join-Path $toolPath $pluginName
$pluginHash = $hashes[$platform]
if (-not (Test-Path -LiteralPath $pluginPath) -or (Get-FileHash -LiteralPath $pluginPath).Hash -ne $pluginHash) {
    New-Item -ItemType Directory -Path $toolPath -Force | Out-Null
    Invoke-WebRequest -Uri "https://github.com/grpc-ecosystem/grpc-gateway/releases/download/v$generatorVersion/$pluginName" -OutFile $pluginPath
    if ((Get-FileHash -LiteralPath $pluginPath).Hash -ne $pluginHash) {
        Remove-Item -LiteralPath $pluginPath
        throw "OpenAPI generator checksum mismatch for $pluginName."
    }
}
if (-not $IsWindows) {
    & chmod '+x' $pluginPath
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to make $pluginPath executable."
    }
}

$goPackageMappings = Get-ChildItem -LiteralPath $protoPath -Recurse -Filter '*.proto' |
    ForEach-Object {
        $relativePath = [System.IO.Path]::GetRelativePath($protoPath, $_.FullName).Replace('\', '/')
        $relativeDirectory = [System.IO.Path]::GetDirectoryName($relativePath).Replace('\', '/').ToLowerInvariant()
        "M$relativePath=github.com/Guidance-Automation/GAAPICommon/gen/$relativeDirectory"
    }
$generatorOptions = @('output_format=json') + $goPackageMappings
$generatorOptionArgument = "--openapiv2_opt=$($generatorOptions -join ',')"

New-Item -ItemType Directory -Path $outputPath -Force | Out-Null

$documents = Get-ChildItem -LiteralPath (Join-Path $protoPath 'Services') -Recurse -Filter '*Service.proto' |
    ForEach-Object { [System.IO.Path]::GetRelativePath($protoPath, $_.FullName).Replace('\', '/') }

foreach ($document in $documents) {
    & $ProtocPath `
        "--proto_path=$protoPath" `
        "--proto_path=$CommonProtosPath" `
        "--proto_path=$StandardImportsPath" `
        "--plugin=protoc-gen-openapiv2=$pluginPath" `
        "--openapiv2_out=$outputPath" `
        $generatorOptionArgument `
        $document

    if ($LASTEXITCODE -ne 0) {
        throw "OpenAPI generation failed for $document with exit code $LASTEXITCODE."
    }
}

Write-Host "Generated $($documents.Count) OpenAPI documents in $outputPath."
