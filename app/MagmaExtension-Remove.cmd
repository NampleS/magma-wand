@echo off
chcp 65001 >nul
title Magma Extension Remove
echo Removing Magma Extension (the Magma app stays)...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; $p=Join-Path $env:TEMP 'MagmaWand-uninstall.ps1'; Invoke-WebRequest -UseBasicParsing 'https://github.com/NampleS/magma-wand/releases/latest/download/uninstall.ps1' -OutFile $p; & $p"
if errorlevel 1 pause
