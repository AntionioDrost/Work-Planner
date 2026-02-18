import tkinter as tk
from datetime import datetime
from tkinter import filedialog, messagebox, ttk

from scheduler import InputFormatError, create_schedule, load_employees, save_schedule


class PlannerApp(tk.Tk):
    def __init__(self) -> None:
        super().__init__()
        self.title("Work Planner")
        self.geometry("760x440")

        self.input_file = tk.StringVar()
        self.output_file = tk.StringVar(value="generated_schedule.xlsx")
        self.start_date = tk.StringVar(value=datetime.today().strftime("%Y-%m-%d"))
        self.end_date = tk.StringVar(value=datetime.today().strftime("%Y-%m-%d"))
        self.workers_per_shift = tk.StringVar(value="2")
        self.web_workers_per_shift = tk.StringVar(value="1")

        self._build_ui()

    def _build_ui(self) -> None:
        frame = ttk.Frame(self, padding=14)
        frame.pack(fill=tk.BOTH, expand=True)

        ttk.Label(frame, text="Employee workbook (.xlsx):").grid(row=0, column=0, sticky="w", pady=4)
        ttk.Entry(frame, textvariable=self.input_file, width=70).grid(row=0, column=1, pady=4)
        ttk.Button(frame, text="Browse", command=self._browse_input).grid(row=0, column=2, padx=6)

        ttk.Label(frame, text="Output schedule file:").grid(row=1, column=0, sticky="w", pady=4)
        ttk.Entry(frame, textvariable=self.output_file, width=70).grid(row=1, column=1, pady=4)
        ttk.Button(frame, text="Save As", command=self._browse_output).grid(row=1, column=2, padx=6)

        ttk.Label(frame, text="Start date (YYYY-MM-DD):").grid(row=2, column=0, sticky="w", pady=4)
        ttk.Entry(frame, textvariable=self.start_date, width=20).grid(row=2, column=1, sticky="w", pady=4)

        ttk.Label(frame, text="End date (YYYY-MM-DD):").grid(row=3, column=0, sticky="w", pady=4)
        ttk.Entry(frame, textvariable=self.end_date, width=20).grid(row=3, column=1, sticky="w", pady=4)

        ttk.Label(frame, text="Workers per shift:").grid(row=4, column=0, sticky="w", pady=4)
        ttk.Entry(frame, textvariable=self.workers_per_shift, width=20).grid(row=4, column=1, sticky="w", pady=4)

        ttk.Label(frame, text="Web workers per shift:").grid(row=5, column=0, sticky="w", pady=4)
        ttk.Entry(frame, textvariable=self.web_workers_per_shift, width=20).grid(row=5, column=1, sticky="w", pady=4)

        ttk.Button(frame, text="Generate Schedule", command=self._generate, style="Accent.TButton").grid(
            row=6, column=0, columnspan=3, pady=16
        )

        self.output_text = tk.Text(frame, height=11, width=100)
        self.output_text.grid(row=7, column=0, columnspan=3, sticky="nsew")

        frame.columnconfigure(1, weight=1)
        frame.rowconfigure(7, weight=1)

    def _browse_input(self) -> None:
        selected = filedialog.askopenfilename(filetypes=[("Excel files", "*.xlsx")])
        if selected:
            self.input_file.set(selected)

    def _browse_output(self) -> None:
        selected = filedialog.asksaveasfilename(
            defaultextension=".xlsx",
            filetypes=[("Excel files", "*.xlsx")],
        )
        if selected:
            self.output_file.set(selected)

    def _log(self, message: str) -> None:
        self.output_text.insert(tk.END, message + "\n")
        self.output_text.see(tk.END)

    def _generate(self) -> None:
        self.output_text.delete("1.0", tk.END)
        try:
            start_date = datetime.strptime(self.start_date.get().strip(), "%Y-%m-%d").date()
            end_date = datetime.strptime(self.end_date.get().strip(), "%Y-%m-%d").date()
            workers_per_shift = int(self.workers_per_shift.get().strip())
            web_workers_per_shift = int(self.web_workers_per_shift.get().strip())

            if not self.input_file.get().strip():
                raise ValueError("Please select an employee workbook file.")
            if end_date < start_date:
                raise ValueError("End date cannot be earlier than start date.")

            self._log("Loading workbook...")
            employees, holidays = load_employees(self.input_file.get().strip())
            self._log(f"Loaded {len(employees)} employees and {len(holidays)} holidays.")

            self._log("Generating schedule...")
            schedule_df, summary_df = create_schedule(
                employees=employees,
                start_date=start_date,
                end_date=end_date,
                holidays=holidays,
                workers_per_shift=workers_per_shift,
                web_workers_per_shift=web_workers_per_shift,
            )

            self._log("Saving schedule file...")
            save_schedule(self.output_file.get().strip(), schedule_df, summary_df)
            self._log(f"Done. Schedule written to: {self.output_file.get().strip()}")
            messagebox.showinfo("Success", "Schedule generated successfully.")

        except (ValueError, InputFormatError) as exc:
            messagebox.showerror("Input error", str(exc))
            self._log(f"Error: {exc}")
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("Unexpected error", str(exc))
            self._log(f"Unexpected error: {exc}")


if __name__ == "__main__":
    app = PlannerApp()
    app.mainloop()
