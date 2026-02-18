param(
  [switch]$Cli,
  [string]$InputExcel,
  [string]$OutputExcel,
  [string]$HolidaysFile = (Join-Path (Get-Location) 'config\\holidays.txt'),
  [string]$WebEmployeesFile = (Join-Path (Get-Location) 'config\\web_employees.txt'),
  [datetime]$StartDate,
  [datetime]$EndDate,
  [int]$NeedMorning = 1,
  [int]$NeedAfternoon = 1,
  [int]$NeedWebMorning = 0,
  [int]$NeedWebAfternoon = 0,
  [int]$MinHoursPerWeek = 8
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Cli) {
  Write-Output "WorkPlanner CLI starting..."
}
else {
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
}

function Normalize-Name {
  param([Parameter(Mandatory)][string]$Name)
  return ($Name -replace '\s+', ' ').Trim()
}

function Try-ParseInt {
  param([string]$Text)
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  $n = 0
  if ([int]::TryParse(($Text.Trim()), [ref]$n)) { return $n }
  return $null
}

function Get-WeekStartMonday {
  param([Parameter(Mandatory)][datetime]$Date)
  # In .NET: Sunday=0, Monday=1, ... Saturday=6
  $dow = [int]$Date.DayOfWeek
  $delta = ($dow - 1)
  if ($delta -lt 0) { $delta += 7 }
  return $Date.Date.AddDays(-$delta)
}

function Parse-HolidayList {
  param(
    [string[]]$Lines
  )
  $set = New-Object 'System.Collections.Generic.HashSet[string]'
  foreach ($line in ($Lines | ForEach-Object { $_ })) {
    if ($null -eq $line) { continue }
    $t = $line.Trim()
    if ($t.Length -eq 0) { continue }
    if ($t.StartsWith('#')) { continue }
    $dt = $null
    if ([datetime]::TryParse($t, [ref]$dt)) {
      [void]$set.Add($dt.Date.ToString('yyyy-MM-dd'))
    }
  }
  return $set
}

function Parse-DateColumnHeader {
  param(
    [Parameter(Mandatory)][string]$Header,
    [Parameter(Mandatory)][int]$YearFallback
  )
  # Example:
  # [06] 02 - 06 February [Monday]
  # [09] 23 - 27 February [Thursday]
  $m = [regex]::Match($Header, '^\s*\[\d+\]\s*(\d{1,2})\s*-\s*(\d{1,2})\s+([A-Za-z]+)\s*\[([A-Za-z]+)\]\s*$', 'IgnoreCase')
  if (-not $m.Success) { return $null }
  $startDay = [int]$m.Groups[1].Value
  $monthName = $m.Groups[3].Value
  $weekdayName = $m.Groups[4].Value

  $monthMap = @{
    January=1; February=2; March=3; April=4; May=5; June=6;
    July=7; August=8; September=9; October=10; November=11; December=12
  }
  $month = $monthMap[($monthName.Substring(0,1).ToUpper() + $monthName.Substring(1).ToLower())]
  if (-not $month) { return $null }

  $weekdayMap = @{
    Monday=0; Tuesday=1; Wednesday=2; Thursday=3; Friday=4; Saturday=5; Sunday=6
  }
  $weekdayKey = ($weekdayName.Substring(0,1).ToUpper() + $weekdayName.Substring(1).ToLower())
  if (-not $weekdayMap.ContainsKey($weekdayKey)) { return $null }
  $offset = [int]$weekdayMap[$weekdayKey]

  try {
    $startDate = [datetime]::new($YearFallback, $month, $startDay)
  } catch {
    return $null
  }
  return $startDate.AddDays($offset).Date
}

function Parse-AvailabilityValue {
  param([string]$Text)
  if ([string]::IsNullOrWhiteSpace($Text)) {
    return [pscustomobject]@{ Morning=$false; Afternoon=$false; FullDay=$false; Hours=0 }
  }
  $t = $Text.Trim()
  switch -Regex ($t) {
    '^9:00\s*-\s*17:00$' { return [pscustomobject]@{ Morning=$true; Afternoon=$true; FullDay=$true; Hours=8 } }
    '^9:00\s*-\s*13:00$' { return [pscustomobject]@{ Morning=$true; Afternoon=$false; FullDay=$false; Hours=4 } }
    '^13:00\s*-\s*17:00$' { return [pscustomobject]@{ Morning=$false; Afternoon=$true; FullDay=$false; Hours=4 } }
    default {
      # Some forms may output multiple selections separated by commas
      $hasMorning = $t -match '9:00\s*-\s*13:00'
      $hasAfternoon = $t -match '13:00\s*-\s*17:00'
      $hasFull = $t -match '9:00\s*-\s*17:00'
      $morning = $hasFull -or $hasMorning
      $afternoon = $hasFull -or $hasAfternoon
      $hours = 0
      if ($hasFull) { $hours = 8 }
      elseif ($morning) { $hours += 4 }
      if (-not $hasFull -and $afternoon) { $hours += 4 }
      return [pscustomobject]@{ Morning=$morning; Afternoon=$afternoon; FullDay=($morning -and $afternoon); Hours=$hours }
    }
  }
}

function Read-ResponsesFromExcel {
  param(
    [Parameter(Mandatory)][string]$Path
  )
  if ($script:Cli) { Write-Host "Entering Read-ResponsesFromExcel. Path=$Path" }

  $year = $null
  $ym = [regex]::Match([System.IO.Path]::GetFileNameWithoutExtension($Path), '(20\d{2})')
  if ($ym.Success) { $year = [int]$ym.Groups[1].Value }
  if (-not $year) { $year = (Get-Date).Year }

  $excel = $null; $pv = $null; $wb = $null; $ws = $null; $used = $null; $data = $null
  try {
    if ($script:Cli) { Write-Host "Starting Excel COM..." }
    $excel = New-Object -ComObject Excel.Application
    if ($script:Cli) { Write-Host "Opening workbook (read-only)..." }
    $excel.Visible = $false
    $excel.DisplayAlerts = $false
    try { Unblock-File -LiteralPath $Path -ErrorAction SilentlyContinue } catch {}
    # Opening via ProtectedView avoids Excel sandbox prompts/hangs for downloaded files.
    if ($script:Cli) { Write-Host "ProtectedViewWindows.Open..." }
    $pv = $excel.ProtectedViewWindows.Open($Path)
    if ($script:Cli) { Write-Host "ProtectedView opened. Getting Workbook..." }
    $wb = $pv.Workbook
    if ($script:Cli) { Write-Host "Workbook acquired. Getting Worksheet(1)..." }
    $ws = $wb.Worksheets.Item(1)
    if ($script:Cli) { Write-Host "Worksheet acquired. Getting UsedRange..." }
    $used = $ws.UsedRange
    if ($script:Cli) { Write-Host "UsedRange acquired. Reading Value2..." }
    $data = $used.Value2
    if ($script:Cli) { Write-Host ("Workbook loaded. Rows={0} Cols={1}" -f ([int]$used.Rows.Count), ([int]$used.Columns.Count)) }

    $rowCount = [int]$used.Rows.Count
    $colCount = [int]$used.Columns.Count
    if ($rowCount -lt 2 -or $colCount -lt 6) {
      throw "Excel file doesn't look like a Google Forms responses export (too small)."
    }

    $headers = @()
    for ($c=1; $c -le $colCount; $c++) {
      $h = $data[1, $c]
      if ($null -eq $h) { $headers += '' } else { $headers += [string]$h }
    }

    $colName = ($headers | Select-Object -Index 2)
    if ($colName -notmatch '^Name$') {
      throw "Expected column 3 header to be 'Name' but got '$colName'."
    }

    $preferredColIndex = $null
    $maxColIndex = $null
    for ($i=0; $i -lt $headers.Count; $i++) {
      if ($headers[$i] -eq 'Preferred # hours scheduled per week') { $preferredColIndex = $i+1 }
      if ($headers[$i] -eq 'Max available # hours per week') { $maxColIndex = $i+1 }
    }
    if (-not $preferredColIndex -or -not $maxColIndex) {
      throw "Could not find 'Preferred # hours scheduled per week' and/or 'Max available # hours per week' columns."
    }

    $dateColumns = @()
    for ($c=4; $c -le $colCount; $c++) {
      $h = $headers[$c-1]
      $dt = Parse-DateColumnHeader -Header $h -YearFallback $year
      if ($dt) {
        $dateColumns += [pscustomobject]@{ Col=$c; Header=$h; Date=$dt }
      }
    }
    if ($dateColumns.Count -eq 0) {
      throw "No date columns detected. Expected headers like '[06] 02 - 06 February [Monday]'."
    }

    $employees = @()
    for ($r=2; $r -le $rowCount; $r++) {
      $rawNameObj = $data[$r, 3]
      $rawName = if ($null -eq $rawNameObj) { '' } else { [string]$rawNameObj }
      if ([string]::IsNullOrWhiteSpace($rawName)) { continue }
      $name = Normalize-Name $rawName
      $preferredObj = $data[$r, $preferredColIndex]
      $maxObj = $data[$r, $maxColIndex]
      $preferredText = if ($null -eq $preferredObj) { '' } else { [string]$preferredObj }
      $maxText = if ($null -eq $maxObj) { '' } else { [string]$maxObj }

      $preferredHours = Try-ParseInt $preferredText
      $maxHours = Try-ParseInt $maxText
      if (-not $maxHours) { $maxHours = 40 }
      if (-not $preferredHours) { $preferredHours = [Math]::Min(24, $maxHours) }

      $availabilityByDate = @{}
      foreach ($dc in $dateColumns) {
        $cellObj = $data[$r, $dc.Col]
        $cellText = if ($null -eq $cellObj) { '' } else { [string]$cellObj }
        $availabilityByDate[$dc.Date.ToString('yyyy-MM-dd')] = Parse-AvailabilityValue $cellText
      }

      $employees += [pscustomobject]@{
        Name = $name
        PreferredHoursPerWeek = $preferredHours
        MaxHoursPerWeek = $maxHours
        AvailabilityByDate = $availabilityByDate
      }
    }

    return [pscustomobject]@{
      YearDetected = $year
      DateColumns = $dateColumns
      Employees = $employees
    }
  }
  finally {
    # In protected view, Workbook.Close can throw "sandboxed" errors. Close the ProtectedView window instead.
    if ($pv) { try { $pv.Close() | Out-Null } catch {} }
    if ($wb) { try { $wb.Close($false) | Out-Null } catch {} }
    if ($excel) { try { $excel.Quit() | Out-Null } catch {} }
    foreach ($o in @($data,$used,$ws,$wb,$pv,$excel)) {
      if ($o) { try { [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($o) | Out-Null } catch {} }
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect(); [GC]::WaitForPendingFinalizers()
  }
}

function Read-WebCapableNames {
  param(
    [string]$Path
  )
  $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  if ([string]::IsNullOrWhiteSpace($Path)) { return $set }
  if (-not (Test-Path -LiteralPath $Path)) { return $set }
  foreach ($line in (Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)) {
    $t = ([string]$line).Trim()
    if ($t.Length -eq 0) { continue }
    if ($t.StartsWith('#')) { continue }
    [void]$set.Add((Normalize-Name $t))
  }
  return $set
}

function New-ScheduleState {
  param(
    [Parameter(Mandatory)][object[]]$Employees
  )
  $state = @{
    HoursByWeek = @{} # weekStart yyyy-MM-dd -> name -> hours
    Assignments = @{} # date yyyy-MM-dd -> @{ Morning=@(); Afternoon=@(); WebMorning=@(); WebAfternoon=@() }
  }
  foreach ($e in $Employees) { }
  return $state
}

function Get-Hours {
  param(
    [hashtable]$HoursByWeek,
    [Parameter(Mandatory)][string]$WeekKey,
    [Parameter(Mandatory)][string]$Name
  )
  if (-not $HoursByWeek.ContainsKey($WeekKey)) { return 0 }
  $wk = $HoursByWeek[$WeekKey]
  if (-not $wk.ContainsKey($Name)) { return 0 }
  return [int]$wk[$Name]
}

function Add-Hours {
  param(
    [hashtable]$HoursByWeek,
    [Parameter(Mandatory)][string]$WeekKey,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][int]$Delta
  )
  if (-not $HoursByWeek.ContainsKey($WeekKey)) { $HoursByWeek[$WeekKey] = @{} }
  if (-not $HoursByWeek[$WeekKey].ContainsKey($Name)) { $HoursByWeek[$WeekKey][$Name] = 0 }
  $HoursByWeek[$WeekKey][$Name] = [int]$HoursByWeek[$WeekKey][$Name] + $Delta
}

function Score-Candidate {
  param(
    [Parameter(Mandatory)][pscustomobject]$Employee,
    [Parameter(Mandatory)][datetime]$Date,
    [Parameter(Mandatory)][string]$WeekKey,
    [Parameter(Mandatory)][hashtable]$HoursByWeek,
    [Parameter(Mandatory)][int]$ShiftHours,
    [Parameter(Mandatory)][bool]$PreferFullDayCandidate,
    [Parameter(Mandatory)][int]$MinPerWeek
  )
  $current = Get-Hours -HoursByWeek $HoursByWeek -WeekKey $WeekKey -Name $Employee.Name
  $after = $current + $ShiftHours
  if ($after -gt $Employee.MaxHoursPerWeek) { return $null }

  $score = 0

  # Strongly encourage satisfying minimum first.
  if ($current -lt $MinPerWeek) {
    $score += 1000
    $score += [Math]::Min(100, ($MinPerWeek - $current) * 10)
  }

  # Encourage reaching preferred hours next.
  if ($current -lt $Employee.PreferredHoursPerWeek) {
    $score += 200
    $score += [Math]::Min(100, ($Employee.PreferredHoursPerWeek - $current))
  }

  # Light fairness: prefer those with fewer hours overall this week.
  $score += [Math]::Max(0, 60 - $current)

  # Full-day preference boost when we are assigning a full-day block.
  if ($PreferFullDayCandidate) { $score += 150 }

  # Slight random tie-breaker (stable-ish but avoids always same person)
  $score += (Get-Random -Minimum 0 -Maximum 10)
  return $score
}

function Build-Schedule {
  param(
    [Parameter(Mandatory)][pscustomobject]$Input,
    [Parameter(Mandatory)][datetime]$StartDate,
    [Parameter(Mandatory)][datetime]$EndDate,
    [Parameter(Mandatory)][System.Collections.Generic.HashSet[string]]$HolidaySet,
    [Parameter(Mandatory)][System.Collections.Generic.HashSet[string]]$WebCapableSet,
    [int]$NeedMorning = 1,
    [int]$NeedAfternoon = 1,
    [int]$NeedWebMorning = 0,
    [int]$NeedWebAfternoon = 0,
    [int]$MinHoursPerWeek = 8
  )

  $employees = $Input.Employees
  $empByName = @{}
  foreach ($e in $employees) { $empByName[$e.Name] = $e }

  $state = New-ScheduleState -Employees $employees
  $warnings = @()

  $dates = @()
  $d = $StartDate.Date
  while ($d -le $EndDate.Date) {
    if ($d.DayOfWeek -ne [DayOfWeek]::Saturday -and $d.DayOfWeek -ne [DayOfWeek]::Sunday) {
      $key = $d.ToString('yyyy-MM-dd')
      if (-not $HolidaySet.Contains($key)) { $dates += $d }
    }
    $d = $d.AddDays(1)
  }

  foreach ($date in $dates) {
    $dateKey = $date.ToString('yyyy-MM-dd')
    $weekKey = (Get-WeekStartMonday $date).ToString('yyyy-MM-dd')
    if (-not $state.Assignments.ContainsKey($dateKey)) {
      $state.Assignments[$dateKey] = @{
        Morning = New-Object System.Collections.Generic.List[string]
        Afternoon = New-Object System.Collections.Generic.List[string]
        WebMorning = New-Object System.Collections.Generic.List[string]
        WebAfternoon = New-Object System.Collections.Generic.List[string]
      }
    }

    $assignedToday = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

    # Helper to test availability
    function Get-AvailFor($emp, $dk) {
      if (-not $emp.AvailabilityByDate.ContainsKey($dk)) { return $null }
      return $emp.AvailabilityByDate[$dk]
    }

    # 1) Full-day assignments first (normal shifts only).
    while (($state.Assignments[$dateKey].Morning.Count -lt $NeedMorning) -and ($state.Assignments[$dateKey].Afternoon.Count -lt $NeedAfternoon)) {
      $bestName = $null
      $bestScore = $null
      foreach ($e in $employees) {
        if ($assignedToday.Contains($e.Name)) { continue }
        $av = Get-AvailFor $e $dateKey
        if (-not $av) { continue }
        if (-not $av.FullDay) { continue }

        $sc = Score-Candidate -Employee $e -Date $date -WeekKey $weekKey -HoursByWeek $state.HoursByWeek -ShiftHours 8 -PreferFullDayCandidate $true -MinPerWeek $MinHoursPerWeek
        if ($null -eq $sc) { continue }
        if (($null -eq $bestScore) -or ($sc -gt $bestScore)) { $bestScore = $sc; $bestName = $e.Name }
      }
      if (-not $bestName) { break }

      $state.Assignments[$dateKey].Morning.Add($bestName)
      $state.Assignments[$dateKey].Afternoon.Add($bestName)
      $assignedToday.Add($bestName) | Out-Null
      Add-Hours -HoursByWeek $state.HoursByWeek -WeekKey $weekKey -Name $bestName -Delta 8
    }

    # 2) Web shifts (morning/afternoon), only for web-capable.
    while ($state.Assignments[$dateKey].WebMorning.Count -lt $NeedWebMorning) {
      $bestName = $null; $bestScore = $null
      foreach ($e in $employees) {
        if (-not $WebCapableSet.Contains($e.Name)) { continue }
        $av = Get-AvailFor $e $dateKey
        if (-not $av -or -not $av.Morning) { continue }
        if ($assignedToday.Contains($e.Name)) { continue } # avoid double-booking same day
        $sc = Score-Candidate -Employee $e -Date $date -WeekKey $weekKey -HoursByWeek $state.HoursByWeek -ShiftHours 4 -PreferFullDayCandidate $false -MinPerWeek $MinHoursPerWeek
        if ($null -eq $sc) { continue }
        if (($null -eq $bestScore) -or ($sc -gt $bestScore)) { $bestScore = $sc; $bestName = $e.Name }
      }
      if (-not $bestName) { break }
      $state.Assignments[$dateKey].WebMorning.Add($bestName)
      $assignedToday.Add($bestName) | Out-Null
      Add-Hours -HoursByWeek $state.HoursByWeek -WeekKey $weekKey -Name $bestName -Delta 4
    }

    while ($state.Assignments[$dateKey].WebAfternoon.Count -lt $NeedWebAfternoon) {
      $bestName = $null; $bestScore = $null
      foreach ($e in $employees) {
        if (-not $WebCapableSet.Contains($e.Name)) { continue }
        $av = Get-AvailFor $e $dateKey
        if (-not $av -or -not $av.Afternoon) { continue }
        if ($assignedToday.Contains($e.Name)) { continue }
        $sc = Score-Candidate -Employee $e -Date $date -WeekKey $weekKey -HoursByWeek $state.HoursByWeek -ShiftHours 4 -PreferFullDayCandidate $false -MinPerWeek $MinHoursPerWeek
        if ($null -eq $sc) { continue }
        if (($null -eq $bestScore) -or ($sc -gt $bestScore)) { $bestScore = $sc; $bestName = $e.Name }
      }
      if (-not $bestName) { break }
      $state.Assignments[$dateKey].WebAfternoon.Add($bestName)
      $assignedToday.Add($bestName) | Out-Null
      Add-Hours -HoursByWeek $state.HoursByWeek -WeekKey $weekKey -Name $bestName -Delta 4
    }

    # 3) Fill remaining normal shifts.
    while ($state.Assignments[$dateKey].Morning.Count -lt $NeedMorning) {
      $bestName = $null; $bestScore = $null
      foreach ($e in $employees) {
        if ($assignedToday.Contains($e.Name)) { continue }
        $av = Get-AvailFor $e $dateKey
        if (-not $av -or -not $av.Morning) { continue }
        $sc = Score-Candidate -Employee $e -Date $date -WeekKey $weekKey -HoursByWeek $state.HoursByWeek -ShiftHours 4 -PreferFullDayCandidate $false -MinPerWeek $MinHoursPerWeek
        if ($null -eq $sc) { continue }
        if (($null -eq $bestScore) -or ($sc -gt $bestScore)) { $bestScore = $sc; $bestName = $e.Name }
      }
      if (-not $bestName) { break }
      $state.Assignments[$dateKey].Morning.Add($bestName)
      $assignedToday.Add($bestName) | Out-Null
      Add-Hours -HoursByWeek $state.HoursByWeek -WeekKey $weekKey -Name $bestName -Delta 4
    }

    while ($state.Assignments[$dateKey].Afternoon.Count -lt $NeedAfternoon) {
      $bestName = $null; $bestScore = $null
      foreach ($e in $employees) {
        if ($assignedToday.Contains($e.Name)) { continue }
        $av = Get-AvailFor $e $dateKey
        if (-not $av -or -not $av.Afternoon) { continue }
        $sc = Score-Candidate -Employee $e -Date $date -WeekKey $weekKey -HoursByWeek $state.HoursByWeek -ShiftHours 4 -PreferFullDayCandidate $false -MinPerWeek $MinHoursPerWeek
        if ($null -eq $sc) { continue }
        if (($null -eq $bestScore) -or ($sc -gt $bestScore)) { $bestScore = $sc; $bestName = $e.Name }
      }
      if (-not $bestName) { break }
      $state.Assignments[$dateKey].Afternoon.Add($bestName)
      $assignedToday.Add($bestName) | Out-Null
      Add-Hours -HoursByWeek $state.HoursByWeek -WeekKey $weekKey -Name $bestName -Delta 4
    }

    # If we couldn't fill required slots, warn.
    if ($state.Assignments[$dateKey].Morning.Count -lt $NeedMorning) {
      $warnings += "Unfilled normal morning slot(s) on $dateKey."
    }
    if ($state.Assignments[$dateKey].Afternoon.Count -lt $NeedAfternoon) {
      $warnings += "Unfilled normal afternoon slot(s) on $dateKey."
    }
    if ($state.Assignments[$dateKey].WebMorning.Count -lt $NeedWebMorning) {
      $warnings += "Unfilled web morning slot(s) on $dateKey."
    }
    if ($state.Assignments[$dateKey].WebAfternoon.Count -lt $NeedWebAfternoon) {
      $warnings += "Unfilled web afternoon slot(s) on $dateKey."
    }
  }

  # Weekly minimum check
  $weeks = ($dates | ForEach-Object { Get-WeekStartMonday $_ } | Sort-Object -Unique)
  foreach ($wk in $weeks) {
    $wkKey = $wk.ToString('yyyy-MM-dd')
    foreach ($e in $employees) {
      $h = Get-Hours -HoursByWeek $state.HoursByWeek -WeekKey $wkKey -Name $e.Name
      if ($e.MaxHoursPerWeek -lt $MinHoursPerWeek) {
        $warnings += "Employee '$($e.Name)' has MaxHoursPerWeek=$($e.MaxHoursPerWeek) < $MinHoursPerWeek; cannot guarantee weekly minimum."
        continue
      }
      if ($h -lt $MinHoursPerWeek) {
        $warnings += "Employee '$($e.Name)' scheduled $h hours for week starting $wkKey (minimum is $MinHoursPerWeek)."
      }
      if ($h -gt $e.MaxHoursPerWeek) {
        $warnings += "Employee '$($e.Name)' exceeds max hours in week starting $wkKey ($h > $($e.MaxHoursPerWeek))."
      }
    }
  }

  return [pscustomobject]@{
    Assignments = $state.Assignments
    HoursByWeek = $state.HoursByWeek
    Warnings = $warnings
  }
}

function Export-ScheduleToExcel {
  param(
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][pscustomobject]$Result,
    [Parameter(Mandatory)][object[]]$Employees
  )

  $excel = $null; $wb = $null
  try {
    $excel = New-Object -ComObject Excel.Application
    $excel.Visible = $false
    $excel.DisplayAlerts = $false
    $wb = $excel.Workbooks.Add()

    # Sheet 1: Schedule
    $ws1 = $wb.Worksheets.Item(1)
    $ws1.Name = 'Schedule'
    $ws1.Cells.Item(1,1).Value2 = 'Date'
    $ws1.Cells.Item(1,2).Value2 = 'Day'
    $ws1.Cells.Item(1,3).Value2 = 'Normal 9-13'
    $ws1.Cells.Item(1,4).Value2 = 'Normal 13-17'
    $ws1.Cells.Item(1,5).Value2 = 'Web 9-13'
    $ws1.Cells.Item(1,6).Value2 = 'Web 13-17'

    $row = 2
    foreach ($dateKey in ($Result.Assignments.Keys | Sort-Object)) {
      $dt = [datetime]::ParseExact($dateKey, 'yyyy-MM-dd', $null)
      $ws1.Cells.Item($row,1).Value2 = $dateKey
      $ws1.Cells.Item($row,2).Value2 = $dt.DayOfWeek.ToString()
      $a = $Result.Assignments[$dateKey]
      $ws1.Cells.Item($row,3).Value2 = ($a.Morning -join ', ')
      $ws1.Cells.Item($row,4).Value2 = ($a.Afternoon -join ', ')
      $ws1.Cells.Item($row,5).Value2 = ($a.WebMorning -join ', ')
      $ws1.Cells.Item($row,6).Value2 = ($a.WebAfternoon -join ', ')
      $row++
    }
    $ws1.Columns.AutoFit() | Out-Null

    # Sheet 2: HoursSummary
    $ws2 = $wb.Worksheets.Add()
    $ws2.Name = 'HoursSummary'

    $weekKeys = ($Result.HoursByWeek.Keys | Sort-Object)
    $ws2.Cells.Item(1,1).Value2 = 'Employee'
    $ws2.Cells.Item(1,2).Value2 = 'Preferred/week'
    $ws2.Cells.Item(1,3).Value2 = 'Max/week'
    for ($i=0; $i -lt $weekKeys.Count; $i++) {
      $ws2.Cells.Item(1, 4+$i).Value2 = "Week $($weekKeys[$i])"
    }
    $r = 2
    foreach ($e in ($Employees | Sort-Object Name)) {
      $ws2.Cells.Item($r,1).Value2 = $e.Name
      $ws2.Cells.Item($r,2).Value2 = $e.PreferredHoursPerWeek
      $ws2.Cells.Item($r,3).Value2 = $e.MaxHoursPerWeek
      for ($i=0; $i -lt $weekKeys.Count; $i++) {
        $wk = $weekKeys[$i]
        $h = 0
        if ($Result.HoursByWeek.ContainsKey($wk) -and $Result.HoursByWeek[$wk].ContainsKey($e.Name)) {
          $h = [int]$Result.HoursByWeek[$wk][$e.Name]
        }
        $ws2.Cells.Item($r, 4+$i).Value2 = $h
      }
      $r++
    }
    $ws2.Columns.AutoFit() | Out-Null

    # Sheet 3: Warnings
    $ws3 = $wb.Worksheets.Add()
    $ws3.Name = 'Warnings'
    $ws3.Cells.Item(1,1).Value2 = 'Warnings / Constraints not met'
    $wr = 2
    foreach ($w in ($Result.Warnings | Select-Object -Unique)) {
      $ws3.Cells.Item($wr,1).Value2 = $w
      $wr++
    }
    $ws3.Columns.AutoFit() | Out-Null

    $wb.SaveAs($OutputPath)
  }
  finally {
    if ($wb) { try { $wb.Close($true) | Out-Null } catch {} }
    if ($excel) { try { $excel.Quit() | Out-Null } catch {} }
    foreach ($o in @($ws1,$ws2,$ws3,$wb,$excel)) {
      if ($o) { try { [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($o) | Out-Null } catch {} }
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect(); [GC]::WaitForPendingFinalizers()
  }
}

function Show-Error {
  param([string]$Message, [string]$Title='WorkPlanner')
  [System.Windows.Forms.MessageBox]::Show($Message, $Title, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
}

function Start-WorkPlannerUI {
  $form = New-Object System.Windows.Forms.Form
  $form.Text = 'WorkPlanner'
  $form.Size = New-Object System.Drawing.Size(820, 650)
  $form.StartPosition = 'CenterScreen'

  $font = New-Object System.Drawing.Font('Segoe UI', 9)
  $form.Font = $font

  $lblFile = New-Object System.Windows.Forms.Label
  $lblFile.Text = 'Availability Excel (Google Forms export)'
  $lblFile.Location = New-Object System.Drawing.Point(12, 15)
  $lblFile.AutoSize = $true

  $txtFile = New-Object System.Windows.Forms.TextBox
  $txtFile.Location = New-Object System.Drawing.Point(12, 38)
  $txtFile.Size = New-Object System.Drawing.Size(670, 23)

  $btnBrowse = New-Object System.Windows.Forms.Button
  $btnBrowse.Text = 'Browse...'
  $btnBrowse.Location = New-Object System.Drawing.Point(690, 36)
  $btnBrowse.Size = New-Object System.Drawing.Size(100, 26)

  $lblDates = New-Object System.Windows.Forms.Label
  $lblDates.Text = 'Date range to schedule'
  $lblDates.Location = New-Object System.Drawing.Point(12, 78)
  $lblDates.AutoSize = $true

  $dtStart = New-Object System.Windows.Forms.DateTimePicker
  $dtStart.Location = New-Object System.Drawing.Point(12, 100)
  $dtStart.Size = New-Object System.Drawing.Size(200, 23)
  $dtStart.Format = 'Short'

  $dtEnd = New-Object System.Windows.Forms.DateTimePicker
  $dtEnd.Location = New-Object System.Drawing.Point(220, 100)
  $dtEnd.Size = New-Object System.Drawing.Size(200, 23)
  $dtEnd.Format = 'Short'

  $grpNeed = New-Object System.Windows.Forms.GroupBox
  $grpNeed.Text = 'Staffing requirements per weekday'
  $grpNeed.Location = New-Object System.Drawing.Point(12, 140)
  $grpNeed.Size = New-Object System.Drawing.Size(780, 95)

  $lblNeedN = New-Object System.Windows.Forms.Label
  $lblNeedN.Text = 'Normal shifts'
  $lblNeedN.Location = New-Object System.Drawing.Point(12, 25)
  $lblNeedN.AutoSize = $true

  $numNeedMorning = New-Object System.Windows.Forms.NumericUpDown
  $numNeedMorning.Location = New-Object System.Drawing.Point(120, 23)
  $numNeedMorning.Minimum = 0
  $numNeedMorning.Maximum = 50
  $numNeedMorning.Value = 1
  $numNeedMorning.Width = 60

  $lblNm = New-Object System.Windows.Forms.Label
  $lblNm.Text = 'needed 9-13'
  $lblNm.Location = New-Object System.Drawing.Point(190, 25)
  $lblNm.AutoSize = $true

  $numNeedAfternoon = New-Object System.Windows.Forms.NumericUpDown
  $numNeedAfternoon.Location = New-Object System.Drawing.Point(300, 23)
  $numNeedAfternoon.Minimum = 0
  $numNeedAfternoon.Maximum = 50
  $numNeedAfternoon.Value = 1
  $numNeedAfternoon.Width = 60

  $lblNa = New-Object System.Windows.Forms.Label
  $lblNa.Text = 'needed 13-17'
  $lblNa.Location = New-Object System.Drawing.Point(370, 25)
  $lblNa.AutoSize = $true

  $lblNeedW = New-Object System.Windows.Forms.Label
  $lblNeedW.Text = 'Web shifts'
  $lblNeedW.Location = New-Object System.Drawing.Point(12, 57)
  $lblNeedW.AutoSize = $true

  $numNeedWebMorning = New-Object System.Windows.Forms.NumericUpDown
  $numNeedWebMorning.Location = New-Object System.Drawing.Point(120, 55)
  $numNeedWebMorning.Minimum = 0
  $numNeedWebMorning.Maximum = 50
  $numNeedWebMorning.Value = 0
  $numNeedWebMorning.Width = 60

  $lblWm = New-Object System.Windows.Forms.Label
  $lblWm.Text = 'needed 9-13'
  $lblWm.Location = New-Object System.Drawing.Point(190, 57)
  $lblWm.AutoSize = $true

  $numNeedWebAfternoon = New-Object System.Windows.Forms.NumericUpDown
  $numNeedWebAfternoon.Location = New-Object System.Drawing.Point(300, 55)
  $numNeedWebAfternoon.Minimum = 0
  $numNeedWebAfternoon.Maximum = 50
  $numNeedWebAfternoon.Value = 0
  $numNeedWebAfternoon.Width = 60

  $lblWa = New-Object System.Windows.Forms.Label
  $lblWa.Text = 'needed 13-17'
  $lblWa.Location = New-Object System.Drawing.Point(370, 57)
  $lblWa.AutoSize = $true

  $grpNeed.Controls.AddRange(@($lblNeedN,$numNeedMorning,$lblNm,$numNeedAfternoon,$lblNa,$lblNeedW,$numNeedWebMorning,$lblWm,$numNeedWebAfternoon,$lblWa))

  $lblMin = New-Object System.Windows.Forms.Label
  $lblMin.Text = 'Minimum hours per employee per week (goal)'
  $lblMin.Location = New-Object System.Drawing.Point(12, 250)
  $lblMin.AutoSize = $true

  $numMin = New-Object System.Windows.Forms.NumericUpDown
  $numMin.Location = New-Object System.Drawing.Point(12, 272)
  $numMin.Minimum = 0
  $numMin.Maximum = 40
  $numMin.Value = 8
  $numMin.Width = 60

  $lblHoliday = New-Object System.Windows.Forms.Label
  $lblHoliday.Text = 'Holidays (one date per line, e.g. 2026-12-25)'
  $lblHoliday.Location = New-Object System.Drawing.Point(12, 310)
  $lblHoliday.AutoSize = $true

  $txtHolidays = New-Object System.Windows.Forms.TextBox
  $txtHolidays.Location = New-Object System.Drawing.Point(12, 332)
  $txtHolidays.Size = New-Object System.Drawing.Size(380, 120)
  $txtHolidays.Multiline = $true
  $txtHolidays.ScrollBars = 'Vertical'

  $btnLoadHolidays = New-Object System.Windows.Forms.Button
  $btnLoadHolidays.Text = 'Load from config\holidays.txt'
  $btnLoadHolidays.Location = New-Object System.Drawing.Point(400, 332)
  $btnLoadHolidays.Size = New-Object System.Drawing.Size(250, 28)

  $lblWeb = New-Object System.Windows.Forms.Label
  $lblWeb.Text = 'Web-capable employees list (optional)'
  $lblWeb.Location = New-Object System.Drawing.Point(12, 470)
  $lblWeb.AutoSize = $true

  $txtWebList = New-Object System.Windows.Forms.TextBox
  $txtWebList.Location = New-Object System.Drawing.Point(12, 492)
  $txtWebList.Size = New-Object System.Drawing.Size(670, 23)
  $txtWebList.Text = (Join-Path (Get-Location) 'config\\web_employees.txt')

  $btnBrowseWeb = New-Object System.Windows.Forms.Button
  $btnBrowseWeb.Text = 'Browse...'
  $btnBrowseWeb.Location = New-Object System.Drawing.Point(690, 490)
  $btnBrowseWeb.Size = New-Object System.Drawing.Size(100, 26)

  $btnGenerate = New-Object System.Windows.Forms.Button
  $btnGenerate.Text = 'Generate schedule'
  $btnGenerate.Location = New-Object System.Drawing.Point(12, 535)
  $btnGenerate.Size = New-Object System.Drawing.Size(200, 36)

  $txtStatus = New-Object System.Windows.Forms.TextBox
  $txtStatus.Location = New-Object System.Drawing.Point(220, 535)
  $txtStatus.Size = New-Object System.Drawing.Size(570, 80)
  $txtStatus.Multiline = $true
  $txtStatus.ReadOnly = $true
  $txtStatus.ScrollBars = 'Vertical'

  $openDlg = New-Object System.Windows.Forms.OpenFileDialog
  $openDlg.Filter = 'Excel files (*.xlsx)|*.xlsx|All files (*.*)|*.*'
  $openDlg.InitialDirectory = (Get-Location).Path

  $btnBrowse.Add_Click({
    if ($openDlg.ShowDialog() -eq 'OK') {
      $txtFile.Text = $openDlg.FileName
      try {
        $input = Read-ResponsesFromExcel -Path $txtFile.Text
        $dates = $input.DateColumns | Select-Object -ExpandProperty Date | Sort-Object
        $dtStart.Value = $dates[0]
        $dtEnd.Value = $dates[-1]
        $txtStatus.Text = "Loaded: $($input.Employees.Count) employees`r`nDetected year: $($input.YearDetected)`r`nAvailable date columns: $($dates[0].ToShortDateString()) .. $($dates[-1].ToShortDateString())"
      } catch {
        Show-Error $_.Exception.Message
      }
    }
  })

  $btnLoadHolidays.Add_Click({
    $p = Join-Path (Get-Location) 'config\\holidays.txt'
    if (Test-Path -LiteralPath $p) {
      $txtHolidays.Lines = Get-Content -LiteralPath $p
    } else {
      Show-Error "No holidays file found at $p"
    }
  })

  $btnBrowseWeb.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = 'Text files (*.txt)|*.txt|All files (*.*)|*.*'
    $dlg.InitialDirectory = (Get-Location).Path
    if ($dlg.ShowDialog() -eq 'OK') { $txtWebList.Text = $dlg.FileName }
  })

  $btnGenerate.Add_Click({
    try {
      if ([string]::IsNullOrWhiteSpace($txtFile.Text)) { throw "Please select an availability Excel file." }
      $input = Read-ResponsesFromExcel -Path $txtFile.Text

      $holidaySet = Parse-HolidayList -Lines $txtHolidays.Lines
      $webSet = Read-WebCapableNames -Path $txtWebList.Text

      $needM = [int]$numNeedMorning.Value
      $needA = [int]$numNeedAfternoon.Value
      $needWM = [int]$numNeedWebMorning.Value
      $needWA = [int]$numNeedWebAfternoon.Value
      $minH = [int]$numMin.Value

      $txtStatus.Text = "Scheduling...`r`nEmployees: $($input.Employees.Count)`r`nDate range: $($dtStart.Value.ToShortDateString()) .. $($dtEnd.Value.ToShortDateString())"
      $form.Refresh()

      $result = Build-Schedule -Input $input -StartDate $dtStart.Value -EndDate $dtEnd.Value -HolidaySet $holidaySet -WebCapableSet $webSet -NeedMorning $needM -NeedAfternoon $needA -NeedWebMorning $needWM -NeedWebAfternoon $needWA -MinHoursPerWeek $minH

      $outDir = Split-Path -Parent $txtFile.Text
      $stamp = (Get-Date).ToString('yyyyMMdd-HHmm')
      $outPath = Join-Path $outDir "ScheduleOutput-$stamp.xlsx"
      Export-ScheduleToExcel -OutputPath $outPath -Result $result -Employees $input.Employees

      $warnCount = ($result.Warnings | Select-Object -Unique).Count
      $txtStatus.Text = "Done.`r`nOutput: $outPath`r`nWarnings: $warnCount (see Warnings sheet)."
    } catch {
      Show-Error $_.Exception.Message
    }
  })

  $form.Controls.AddRange(@(
    $lblFile,$txtFile,$btnBrowse,
    $lblDates,$dtStart,$dtEnd,
    $grpNeed,
    $lblMin,$numMin,
    $lblHoliday,$txtHolidays,$btnLoadHolidays,
    $lblWeb,$txtWebList,$btnBrowseWeb,
    $btnGenerate,$txtStatus
  ))

  [void]$form.ShowDialog()
}

if ($Cli) {
  if ([string]::IsNullOrWhiteSpace($InputExcel)) {
    throw "CLI mode requires -InputExcel <path-to-xlsx>."
  }
  Write-Output "Loading responses..."
  Write-Output ("script:Cli in CLI block: " + $script:Cli)
  Write-Output ("Read-ResponsesFromExcel resolved as: " + (Get-Command Read-ResponsesFromExcel).CommandType)
  Write-Output ("Normalize-Name test: " + (Normalize-Name "  a   b  "))
  Write-Output ("InputExcel exists: " + (Test-Path -LiteralPath $InputExcel))
  $input = Read-ResponsesFromExcel $InputExcel
  Write-Output "Loaded $($input.Employees.Count) employees."
  $dates = $input.DateColumns | Select-Object -ExpandProperty Date | Sort-Object

  if (-not $PSBoundParameters.ContainsKey('StartDate')) { $StartDate = $dates[0] }
  if (-not $PSBoundParameters.ContainsKey('EndDate')) { $EndDate = $dates[-1] }
  Write-Output ("Scheduling range: {0} .. {1}" -f $StartDate.ToString('yyyy-MM-dd'), $EndDate.ToString('yyyy-MM-dd'))

  $holidayLines = @()
  if ($HolidaysFile -and (Test-Path -LiteralPath $HolidaysFile)) {
    $holidayLines = Get-Content -LiteralPath $HolidaysFile
  }
  $holidaySet = Parse-HolidayList -Lines $holidayLines
  $webSet = Read-WebCapableNames -Path $WebEmployeesFile

  Write-Output "Building schedule..."
  $result = Build-Schedule -Input $input -StartDate $StartDate -EndDate $EndDate -HolidaySet $holidaySet -WebCapableSet $webSet -NeedMorning $NeedMorning -NeedAfternoon $NeedAfternoon -NeedWebMorning $NeedWebMorning -NeedWebAfternoon $NeedWebAfternoon -MinHoursPerWeek $MinHoursPerWeek

  if ([string]::IsNullOrWhiteSpace($OutputExcel)) {
    $outDir = Split-Path -Parent $InputExcel
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmm')
    $OutputExcel = Join-Path $outDir "ScheduleOutput-$stamp.xlsx"
  }

  Write-Output "Exporting to Excel..."
  Export-ScheduleToExcel -OutputPath $OutputExcel -Result $result -Employees $input.Employees
  Write-Output "Output: $OutputExcel"
  $warnCount = ($result.Warnings | Select-Object -Unique).Count
  Write-Output "Warnings: $warnCount"
}
else {
  Start-WorkPlannerUI
}

