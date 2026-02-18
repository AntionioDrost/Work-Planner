# Work Planner

Desktop Python app that generates weekly work schedules from an Excel file and can be packaged as a Windows `.exe`.

## What it supports

- Imports employee availability from an Excel workbook.
- Skips weekends automatically.
- Skips holidays listed in a `Holidays` sheet.
- Uses exactly two shifts per day:
  - `9-13`
  - `13-17`
- Prioritizes employees who prefer full days when possible.
- Respects each employee's:
  - `max_hours_per_week`
  - `preferred_hours_per_week`
- Tries to keep everyone at **minimum 8 hours per week** when availability allows.
- Supports web shifts via `web_eligible` plus configurable `web_workers_per_shift`.

## Excel input format

Create a workbook with these sheets:

### Sheet 1: `Employees`
Required columns:

- `employee`
- `max_hours_per_week`
- `preferred_hours_per_week`
- `web_eligible` (`yes/no`, `true/false`, `1/0`)
- `full_day_preference` (`yes/no`, etc.)

Availability columns:

- One column per shift in this format: `YYYY-MM-DD 9-13` or `YYYY-MM-DD 13-17`
- Example: `2026-03-02 9-13`

Cell values for availability can be `yes/no`, `true/false`, `1/0`.

### Sheet 2: `Holidays`

- Put holiday dates in the first column.
- Any date listed here is excluded from scheduling.

## Run locally

```bash
python -m pip install -r requirements.txt
python planner_app.py
```

## Build Windows executable

### Option A (Windows command prompt)

```bat
build_exe.bat
```

### Option B (manual)

```bash
python -m pip install -r requirements.txt
pyinstaller --noconfirm --onefile --windowed --name WorkPlanner planner_app.py
```

Output executable:

- `dist/WorkPlanner.exe`

## Create a template workbook

```bash
python create_template.py
```

This creates `employee_template.xlsx` with example structure.
