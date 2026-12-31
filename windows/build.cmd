@echo off
rem Builds windows\out\XeneonTouch.exe. Needs the .NET 10 SDK.
dotnet publish "%~dp0XeneonTouch" -c Release -o "%~dp0out"
