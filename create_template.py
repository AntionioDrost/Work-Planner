from datetime import date, timedelta

import pandas as pd


def create_template(path: str = "employee_template.xlsx") -> None:
    start = date.today()
    days = [start + timedelta(days=i) for i in range(14)]
    weekdays = [d for d in days if d.weekday() < 5]

    shift_columns = []
    for d in weekdays:
        shift_columns.append(f"{d.isoformat()} 9-13")
        shift_columns.append(f"{d.isoformat()} 13-17")

    base = {
        "employee": ["Alice", "Bob", "Charlie"],
        "max_hours_per_week": [20, 24, 16],
        "preferred_hours_per_week": [16, 20, 12],
        "web_eligible": ["yes", "no", "yes"],
        "full_day_preference": ["yes", "no", "yes"],
    }

    for col in shift_columns:
        base[col] = ["yes", "yes", "no"]

    employee_df = pd.DataFrame(base)
    holiday_df = pd.DataFrame({"date": []})

    with pd.ExcelWriter(path, engine="openpyxl") as writer:
        employee_df.to_excel(writer, sheet_name="Employees", index=False)
        holiday_df.to_excel(writer, sheet_name="Holidays", index=False)


if __name__ == "__main__":
    create_template()
