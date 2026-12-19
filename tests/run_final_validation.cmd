@echo off
setlocal
pushd "%~dp0.."
"tests\.venv\Scripts\python.exe" "tests\bootstrap_final_validation.py"
set "result=%errorlevel%"
popd
endlocal & exit /b %result%
