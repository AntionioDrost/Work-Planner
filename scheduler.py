from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from typing import Dict, List, Tuple

import pandas as pd

SHIFT_DEFINITIONS = {
    "9-13": (9, 13),
    "13-17": (13, 17),
}
SHIFT_HOURS = 4


@dataclass
class Employee:
    name: str
    max_hours_per_week: float
    preferred_hours_per_week: float
    web_eligible: bool
    full_day_preference: bool
    availability: Dict[Tuple[date, str], bool] = field(default_factory=dict)


class InputFormatError(ValueError):
    pass


def _normalize_bool(value) -> bool:
    if pd.isna(value):
        return False
    if isinstance(value, bool):
        return value
    text = str(value).strip().lower()
    return text in {"1", "true", "yes", "y", "x"}


def _parse_shift_column(column_name: str) -> Tuple[date, str] | None:
    """
    Supports columns in either format:
      - 2026-03-01 9-13
      - 2026-03-01_9-13
      - 2026-03-01|9-13
    """
    normalized = str(column_name).strip().replace("_", " ").replace("|", " ")
    pieces = normalized.split()
    if len(pieces) != 2:
        return None

    date_part, shift_part = pieces
    if shift_part not in SHIFT_DEFINITIONS:
        return None

    try:
        parsed_date = datetime.strptime(date_part, "%Y-%m-%d").date()
    except ValueError:
        return None
    return parsed_date, shift_part


def _extract_holidays(workbook_path: str) -> set[date]:
    holidays: set[date] = set()
    excel_data = pd.ExcelFile(workbook_path)
    if "Holidays" not in excel_data.sheet_names:
        return holidays

    holiday_df = pd.read_excel(workbook_path, sheet_name="Holidays")
    if holiday_df.empty:
        return holidays

    first_column = holiday_df.columns[0]
    for raw in holiday_df[first_column].dropna().tolist():
        parsed = pd.to_datetime(raw, errors="coerce")
        if pd.isna(parsed):
            continue
        holidays.add(parsed.date())
    return holidays


def load_employees(workbook_path: str) -> Tuple[List[Employee], set[date]]:
    df = pd.read_excel(workbook_path, sheet_name="Employees")

    required_columns = {
        "employee",
        "max_hours_per_week",
        "preferred_hours_per_week",
        "web_eligible",
        "full_day_preference",
    }

    normalized_columns = {str(c).strip().lower(): c for c in df.columns}
    missing = [c for c in required_columns if c not in normalized_columns]
    if missing:
        raise InputFormatError(
            "Missing required columns in Employees sheet: " + ", ".join(sorted(missing))
        )

    shift_columns: Dict[str, Tuple[date, str]] = {}
    for col in df.columns:
        parsed = _parse_shift_column(col)
        if parsed:
            shift_columns[col] = parsed

    if not shift_columns:
        raise InputFormatError(
            "No shift availability columns found. Add columns like '2026-03-01 9-13'."
        )

    employees: List[Employee] = []
    for _, row in df.iterrows():
        employee = Employee(
            name=str(row[normalized_columns["employee"]]).strip(),
            max_hours_per_week=float(row[normalized_columns["max_hours_per_week"]]),
            preferred_hours_per_week=float(row[normalized_columns["preferred_hours_per_week"]]),
            web_eligible=_normalize_bool(row[normalized_columns["web_eligible"]]),
            full_day_preference=_normalize_bool(
                row[normalized_columns["full_day_preference"]]
            ),
        )

        for col_name, key in shift_columns.items():
            employee.availability[key] = _normalize_bool(row[col_name])

        employees.append(employee)

    holidays = _extract_holidays(workbook_path)
    return employees, holidays


def _daterange(start: date, end: date) -> List[date]:
    days = []
    current = start
    while current <= end:
        days.append(current)
        current += timedelta(days=1)
    return days


def _group_by_week(days: List[date]) -> Dict[Tuple[int, int], List[date]]:
    grouped: Dict[Tuple[int, int], List[date]] = {}
    for day in days:
        key = day.isocalendar()[:2]  # (year, week)
        grouped.setdefault(key, []).append(day)
    return grouped


def _candidate_score(
    employee: Employee,
    day: date,
    shift: str,
    weekly_hours: Dict[str, float],
    assigned_today: Dict[str, set[str]],
    require_web: bool,
) -> float:
    if require_web and not employee.web_eligible:
        return float("-inf")

    if not employee.availability.get((day, shift), False):
        return float("-inf")

    if shift in assigned_today.get(employee.name, set()):
        return float("-inf")

    projected = weekly_hours.get(employee.name, 0.0) + SHIFT_HOURS
    if projected > employee.max_hours_per_week:
        return float("-inf")

    min_target_gap = max(0.0, 8 - weekly_hours.get(employee.name, 0.0))
    preferred_gap = max(0.0, employee.preferred_hours_per_week - weekly_hours.get(employee.name, 0.0))
    dual_available = employee.availability.get((day, "9-13"), False) and employee.availability.get((day, "13-17"), False)

    score = 0.0
    score += min_target_gap * 20
    score += preferred_gap * 3
    score -= weekly_hours.get(employee.name, 0.0)

    if employee.full_day_preference and dual_available:
        score += 25

    return score


def create_schedule(
    employees: List[Employee],
    start_date: date,
    end_date: date,
    holidays: set[date],
    workers_per_shift: int = 2,
    web_workers_per_shift: int = 1,
) -> Tuple[pd.DataFrame, pd.DataFrame]:
    if workers_per_shift < 1:
        raise ValueError("workers_per_shift must be at least 1")

    if web_workers_per_shift < 0 or web_workers_per_shift > workers_per_shift:
        raise ValueError("web_workers_per_shift must be between 0 and workers_per_shift")

    working_days = [
        d
        for d in _daterange(start_date, end_date)
        if d.weekday() < 5 and d not in holidays
    ]

    weeks = _group_by_week(working_days)
    assignments: List[Dict[str, str]] = []
    summary_rows: List[Dict[str, str | float]] = []

    for _, days in sorted(weeks.items()):
        weekly_hours: Dict[str, float] = {employee.name: 0 for employee in employees}

        for day in sorted(days):
            assigned_today: Dict[str, set[str]] = {employee.name: set() for employee in employees}

            # Phase 1: Try to assign full-day employees first.
            for employee in sorted(
                employees,
                key=lambda e: (
                    not e.full_day_preference,
                    weekly_hours.get(e.name, 0.0),
                ),
            ):
                if not employee.full_day_preference:
                    continue

                if not employee.availability.get((day, "9-13"), False):
                    continue
                if not employee.availability.get((day, "13-17"), False):
                    continue
                if weekly_hours[employee.name] + 2 * SHIFT_HOURS > employee.max_hours_per_week:
                    continue

                am_count = sum(1 for a in assignments if a["date"] == day.isoformat() and a["shift"] == "9-13")
                pm_count = sum(1 for a in assignments if a["date"] == day.isoformat() and a["shift"] == "13-17")
                if am_count >= workers_per_shift or pm_count >= workers_per_shift:
                    continue

                assignments.append(
                    {
                        "date": day.isoformat(),
                        "shift": "9-13",
                        "employee": employee.name,
                        "assignment_type": "web" if employee.web_eligible else "onsite",
                    }
                )
                assignments.append(
                    {
                        "date": day.isoformat(),
                        "shift": "13-17",
                        "employee": employee.name,
                        "assignment_type": "web" if employee.web_eligible else "onsite",
                    }
                )
                assigned_today[employee.name].update({"9-13", "13-17"})
                weekly_hours[employee.name] += 2 * SHIFT_HOURS

            for shift in ["9-13", "13-17"]:
                # compute remaining slots for this shift
                current_shift_rows = [
                    a for a in assignments if a["date"] == day.isoformat() and a["shift"] == shift
                ]
                slots_left = workers_per_shift - len(current_shift_rows)
                if slots_left <= 0:
                    continue

                web_already = sum(1 for a in current_shift_rows if a["assignment_type"] == "web")
                web_needed = max(0, web_workers_per_shift - web_already)

                def fill_slots(require_web: bool, amount: int) -> None:
                    nonlocal assignments
                    if amount <= 0:
                        return

                    ranked = sorted(
                        employees,
                        key=lambda e: _candidate_score(
                            e,
                            day,
                            shift,
                            weekly_hours,
                            assigned_today,
                            require_web,
                        ),
                        reverse=True,
                    )

                    filled = 0
                    for candidate in ranked:
                        score = _candidate_score(
                            candidate,
                            day,
                            shift,
                            weekly_hours,
                            assigned_today,
                            require_web,
                        )
                        if score == float("-inf"):
                            continue

                        assignments.append(
                            {
                                "date": day.isoformat(),
                                "shift": shift,
                                "employee": candidate.name,
                                "assignment_type": "web"
                                if require_web
                                else ("web" if candidate.web_eligible else "onsite"),
                            }
                        )
                        assigned_today[candidate.name].add(shift)
                        weekly_hours[candidate.name] += SHIFT_HOURS
                        filled += 1
                        if filled >= amount:
                            break

                fill_slots(True, min(web_needed, slots_left))

                current_shift_rows = [
                    a for a in assignments if a["date"] == day.isoformat() and a["shift"] == shift
                ]
                remaining = workers_per_shift - len(current_shift_rows)
                fill_slots(False, remaining)

        for employee in employees:
            summary_rows.append(
                {
                    "week": f"{days[0].isocalendar().year}-W{days[0].isocalendar().week}",
                    "employee": employee.name,
                    "scheduled_hours": weekly_hours.get(employee.name, 0.0),
                    "preferred_hours_per_week": employee.preferred_hours_per_week,
                    "max_hours_per_week": employee.max_hours_per_week,
                    "min_target_met": weekly_hours.get(employee.name, 0.0) >= 8,
                }
            )

    schedule_df = pd.DataFrame(assignments).sort_values(by=["date", "shift", "employee"])
    summary_df = pd.DataFrame(summary_rows)
    return schedule_df, summary_df


def save_schedule(output_path: str, schedule_df: pd.DataFrame, summary_df: pd.DataFrame) -> None:
    with pd.ExcelWriter(output_path, engine="openpyxl") as writer:
        schedule_df.to_excel(writer, sheet_name="Schedule", index=False)
        summary_df.to_excel(writer, sheet_name="Summary", index=False)
