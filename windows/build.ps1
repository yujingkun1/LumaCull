$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
python -m PyInstaller --noconfirm --clean --onedir --windowed --name LumaCull --icon LumaCull.ico --add-data 'LumaCull.ico:.' --add-data 'models:models' --add-data '..\Resources\Looks.json:.' --add-data '..\mobile\web:web' --collect-all rawpy --collect-all pillow_heif --hidden-import win32com.shell.shell --hidden-import win32com.shell.shellcon --hidden-import win32com.server.policy --hidden-import win32com.server.exception --hidden-import win32com.server.util --hidden-import pythoncom --hidden-import pywintypes --hidden-import win32timezone --exclude-module tkinter --exclude-module matplotlib --exclude-module scipy --exclude-module torch --exclude-module pandas app.py
if ($LASTEXITCODE -ne 0) { throw 'Build failed' }
Copy-Item 'README.txt' 'dist/LumaCull/'
Copy-Item 'licenses' 'dist/LumaCull/licenses' -Recurse -Force
$env:LUMACULL_SMOKE_LOG = "$PWD/smoke.log"
$process = Start-Process 'dist/LumaCull/LumaCull.exe' -ArgumentList '--smoke-test' -PassThru
if (!$process.WaitForExit(120000)) { $process.Kill(); throw 'Packaged app did not complete the smoke test' }
if ($process.ExitCode -ne 0) { if (Test-Path smoke.log) { Get-Content smoke.log }; throw "Packaged app smoke test failed ($($process.ExitCode))" }
7z a -tzip -mx=5 'LumaCull-Windows-x64.zip' './dist/LumaCull'
if ($LASTEXITCODE -ne 0) { throw 'Failed to archive' }
