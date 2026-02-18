@echo off
python -m pip install -r requirements.txt
pyinstaller --noconfirm --onefile --windowed --name WorkPlanner planner_app.py
echo Build complete. EXE is in dist\WorkPlanner.exe
