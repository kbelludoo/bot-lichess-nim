@echo off
echo ==================================================================
echo   Compilando Lichess Bot Hibrido (Nim 2.2 + Odin Core)
echo ==================================================================

echo [1/2] Compilando Odin Core (engine_core.dll)...
odin build engine_core.odin -file -build-mode:dll -out:engine_core.dll -o:speed
if %ERRORLEVEL% NEQ 0 (
    echo [ERRO] Falha na compilacao do Odin Core!
    exit /b %ERRORLEVEL%
)

echo [2/2] Compilando Bot Nim (main.exe)...
nim c -d:release -d:ssl -o:bot-lichess.exe main.nim
if %ERRORLEVEL% NEQ 0 (
    echo [ERRO] Falha na compilacao do Bot Nim!
    exit /b %ERRORLEVEL%
)

echo.
echo ==================================================================
echo  Build concluido com sucesso!
echo  Para rodar o bot: .\bot-lichess.exe
echo  Para rodar os benchmarks: .\benchmark_comparison.exe
echo ==================================================================
