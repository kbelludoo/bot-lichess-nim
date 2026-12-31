@echo off
echo ==================================================================
echo   Compilando Lichess Bot (Nim puro, IA ternaria 4xG512)
echo ==================================================================

echo Compilando Bot Nim (bot-lichess.exe)...
nim c -d:release -d:ssl -o:bot-lichess.exe main.nim
if %ERRORLEVEL% NEQ 0 (
    echo [ERRO] Falha na compilacao do Bot Nim!
    exit /b %ERRORLEVEL%
)

echo.
echo ==================================================================
echo  Build concluido com sucesso!
echo  Para rodar o bot: .\bot-lichess.exe
echo ==================================================================
