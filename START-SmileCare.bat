@echo off
title SmileCare - start
cd /d "%~dp0"

echo Checking Docker Desktop...
docker info >nul 2>&1
if errorlevel 1 (
  echo.
  echo  Docker Desktop is not running. Open Docker Desktop from the Start menu,
  echo  wait until it says "Engine running", then double-click this file again.
  echo.
  pause
  exit /b 1
)

echo Starting n8n, WhatsApp (WAHA), Postgres and the website...
docker compose up -d
if errorlevel 1 ( pause & exit /b 1 )

rem --- read the ngrok domain from .env (PUBLIC_URL=https://xxx.ngrok-free.dev/) ---
set "PUBLIC_URL="
for /f "usebackq tokens=1,* delims==" %%a in (".env") do if /i "%%a"=="PUBLIC_URL" set "PUBLIC_URL=%%b"
set "DOMAIN=%PUBLIC_URL:https://=%"
if defined DOMAIN if "%DOMAIN:~-1%"=="/" set "DOMAIN=%DOMAIN:~0,-1%"

if defined DOMAIN (
  echo Starting ngrok in its own window - keep that window open for voice calls...
  start "ngrok - keep open for Vapi voice calls" ngrok http --url=%DOMAIN% 5678
) else (
  echo PUBLIC_URL is empty in .env, so ngrok was not started - voice calls will not work.
)

echo Waiting for n8n to be ready...
:wait
curl -s -o nul http://localhost:5678/healthz
if errorlevel 1 ( timeout /t 2 >nul & goto wait )

start "" http://localhost:5678
echo.
echo  Ready!
echo    n8n editor ......... http://localhost:5678
echo    Clinic website ..... http://localhost:8080
echo    Live CRM board ..... http://localhost:8080/crm.html
echo    WhatsApp (WAHA) .... http://localhost:3000/dashboard   (user: admin, password: see .env)
echo.
pause
