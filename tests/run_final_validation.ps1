$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$python = 'C:\Users\USER\AppData\Local\Python\pythoncore-3.14-64\python.exe'
$venvPython = Join-Path $PSScriptRoot '.venv\Scripts\python.exe'
$browserPath = Join-Path $PSScriptRoot '.playwright-browsers'

function ConvertFrom-SecureInput([string]$Prompt) {
    $secureValue = Read-Host -Prompt $Prompt -AsSecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureValue)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        $secureValue.Dispose()
    }
}

Push-Location $projectRoot
try {
    if (-not (Test-Path -LiteralPath $venvPython -PathType Leaf)) {
        if (-not (Test-Path -LiteralPath $python -PathType Leaf)) {
            throw 'Python 3.14 não foi localizado no caminho informado; nada foi instalado nem executado.'
        }
        & $python -m venv tests/.venv
        if ($LASTEXITCODE -ne 0) { throw 'Falha ao criar o ambiente virtual local.' }
    }

    & $venvPython -c 'import psycopg, playwright' 2>$null
    if ($LASTEXITCODE -ne 0) {
        & $venvPython -m pip install -r tests/requirements-automation.txt
        if ($LASTEXITCODE -ne 0) { throw 'Falha ao instalar dependências no ambiente virtual de tests/.' }
    }

    $env:PLAYWRIGHT_BROWSERS_PATH = $browserPath
    $chromiumExists = Get-ChildItem -LiteralPath $browserPath -Directory -Filter 'chromium-*' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $chromiumExists) {
        & $venvPython -m playwright install chromium
        if ($LASTEXITCODE -ne 0) { throw 'Falha ao preparar Chromium no diretório isolado de tests/.' }
    }

    & $venvPython -m compileall -q tests
    if ($LASTEXITCODE -ne 0) { throw 'Verificação de sintaxe Python falhou; nenhuma conexão foi aberta.' }

    $env:MADU_TEST_PROJECT_NAME = 'madu-agenda-teste'
    $env:MADU_TEST_PROJECT_REF = Read-Host 'Project ref de madu-agenda-teste no Dashboard'
    $env:MADU_TEST_SUPABASE_URL = Read-Host 'Project URL de madu-agenda-teste'
    $env:MADU_TEST_SUPABASE_ANON_KEY = Read-Host 'Chave anon/publishable pública de madu-agenda-teste'
    $env:MADU_TEST_DB_HOST = "db.$($env:MADU_TEST_PROJECT_REF).supabase.co"
    $env:MADU_TEST_DB_PORT = '5432'
    $env:MADU_TEST_DB_NAME = 'postgres'
    $env:MADU_TEST_DB_USER = 'postgres'
    $env:MADU_TEST_ADMIN_EMAIL = Read-Host 'E-mail da administradora exclusiva de teste'
    $env:MADU_TEST_DB_PASSWORD = ConvertFrom-SecureInput 'Senha PostgreSQL de madu-agenda-teste (oculta)'
    $env:MADU_TEST_ADMIN_PASSWORD = ConvertFrom-SecureInput 'Senha Auth da administradora de teste (oculta)'
    $env:MADU_TEST_AUTOMATION_AUTHORIZED = 'I_CONFIRM_MADU_AGENDA_TEST_ONLY'

    & $venvPython tests/run_final_validation.py
    if ($LASTEXITCODE -ne 0) { throw 'A rodada consolidada reportou reprovação. Consulte somente o resumo sem dados de credencial.' }
}
finally {
    Remove-Item Env:MADU_TEST_PROJECT_NAME -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_PROJECT_REF -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_SUPABASE_URL -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_SUPABASE_ANON_KEY -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_DB_HOST -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_DB_PORT -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_DB_NAME -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_DB_USER -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_ADMIN_EMAIL -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_DB_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_ADMIN_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:MADU_TEST_AUTOMATION_AUTHORIZED -ErrorAction SilentlyContinue
    Remove-Item Env:PLAYWRIGHT_BROWSERS_PATH -ErrorAction SilentlyContinue
    Pop-Location
}
