# Builds Y3 for Windows as one folder, and that folder as a zip, in desktop/dist:
#   y3-ide.exe, y3.exe, the engine library with GMP beside it, the examples and the licences.
# Needs dune (the opam switch's environment) and cargo on PATH. Run it from anywhere.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
$version = (Select-String -Path "$PSScriptRoot\ide\Cargo.toml" -Pattern '^version = "(.+)"').Matches[0].Groups[1].Value
$name = "y3-$version-windows-x64"
$out = "$PSScriptRoot\dist\$name"

function Invoke-Tool { & $args[0] @($args | Select-Object -Skip 1); if ($LASTEXITCODE) { throw "$($args -join ' ') ended with $LASTEXITCODE" } }

Push-Location $root
Invoke-Tool dune build --profile release ./engine
Push-Location $PSScriptRoot # where the Rust toolchain is pinned
Invoke-Tool cargo build --release --locked -p y3-ide
$crates = (cargo metadata --format-version 1 --locked --filter-platform x86_64-pc-windows-msvc | ConvertFrom-Json).packages
Pop-Location; Pop-Location

if (Test-Path $out) { Remove-Item -Recurse -Force -Confirm:$false $out }
New-Item -ItemType Directory -Force "$out\licences" | Out-Null
$engine = "$root\_build\default\engine"
Copy-Item "$PSScriptRoot\target\release\y3-ide.exe", "$engine\bin\y3.exe", "$engine\native\y3_engine.dll", "$engine\native\libgmp-10.dll", "$root\LICENSE" $out
Get-ChildItem $out -File | ForEach-Object { $_.IsReadOnly = $false }
foreach ($file in 'y3.exe', 'y3_engine.dll') { Invoke-Tool x86_64-w64-mingw32-strip "$out\$file" }
Copy-Item -Recurse "$root\examples" "$out\examples"

# ---- What is in it, and under what terms. Each licence's text once, with who uses it.
Copy-Item "$PSScriptRoot\fonts\OFL-*.txt", "$PSScriptRoot\licences\*" "$out\licences"
$texts = [ordered]@{}
function Add-Text($who, $file) {
  $text = [IO.File]::ReadAllText($file).Replace("`r`n", "`n").Trim()
  if (-not $texts.Contains($text)) { $texts[$text] = [Collections.Generic.List[string]]::new() }
  $texts[$text].Add($who)
}
$lines = [Collections.Generic.List[string]]::new()
foreach ($c in $crates | Where-Object { $_.source } | Sort-Object name, version) {
  $lines.Add("$($c.name) $($c.version)  $($c.license)  $($c.repository)")
  $folder = Split-Path $c.manifest_path
  # A crate of a workspace keeps the licence at the workspace's top.
  $found = @(Get-ChildItem $folder -File | Where-Object Name -match '^(LICEN[CS]E|COPYING|NOTICE|UNLICENSE)')
  if (-not $found -and $c.source -like 'git*') { $found = @(Get-ChildItem (Join-Path $folder '..\..') -File | Where-Object Name -match '^(LICEN[CS]E|COPYING|NOTICE)') }
  foreach ($f in $found) { Add-Text "$($c.name) $($c.version)" $f.FullName }
}
foreach ($p in 'ocaml', 'zarith', 'sedlex', 'gen', 'yojson', 'otoml', 'uucp', 'uuseg', 'cmdliner', 'menhirLib', 'wasm') {
  $opam = Get-ChildItem "$env:OPAM_SWITCH_PREFIX\.opam-switch\packages" -Directory -Filter "$p.*" | Select-Object -First 1
  $licence = (Select-String -Path "$($opam.FullName)\opam" -Pattern '^license: *"(.+)"').Matches | Select-Object -First 1
  $lines.Add("$($opam.Name)  $(if ($licence) { $licence.Groups[1].Value } else { 'LGPL-2.1-or-later WITH OCaml-LGPL-linking-exception' })  (opam)")
  $f = Get-ChildItem "$env:OPAM_SWITCH_PREFIX\doc\$p" -File -ErrorAction SilentlyContinue | Where-Object Name -match '^LICENSE' | Select-Object -First 1
  if ($f) { Add-Text $opam.Name $f.FullName }
}
$body = ($texts.GetEnumerator() | ForEach-Object { "`n" + ('-' * 88) + "`n" + (($_.Value | Select-Object -Unique) -join ', ') + "`n`n" + $_.Key }) -join "`n"
[IO.File]::WriteAllText("$out\licences\third-party.txt", "What Y3 is built from, beside GMP and the fonts (which have files of their own here).`n`n" + ($lines -join "`n") + "`n" + $body + "`n")

$zip = "$PSScriptRoot\dist\$name.zip"
if (Test-Path $zip) { Remove-Item -Confirm:$false $zip }
Compress-Archive $out $zip
Get-ChildItem $out -File | ForEach-Object { '{0,8:n1} MB  {1}' -f ($_.Length / 1MB), $_.Name }
'{0,8:n1} MB  {1}' -f ((Get-Item $zip).Length / 1MB), $zip
