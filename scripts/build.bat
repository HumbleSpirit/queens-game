@echo off
rem Build Queens.exe on Windows. PyInstaller does not cross-compile:
rem run this on Windows (or a windows-latest CI runner).
cd /d %~dp0..
py -m pip install --upgrade pyinstaller
py -m PyInstaller --onefile --windowed --name Queens main.py
echo Binary: dist\Queens.exe
