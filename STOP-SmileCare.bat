@echo off
title SmileCare - stop
cd /d "%~dp0"
echo Stopping SmileCare (your data, workflows and WhatsApp login are kept)...
docker compose stop
taskkill /im ngrok.exe /f >nul 2>&1
echo.
echo  Stopped. You can now use your own n8n again (type n8n in the terminal).
echo.
pause
