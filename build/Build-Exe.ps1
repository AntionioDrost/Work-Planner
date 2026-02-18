param(
  [string]$ScriptPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'WorkPlanner.ps1'),
  [string]$OutExePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'WorkPlanner.exe')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $ScriptPath)) {
  throw "Script not found: $ScriptPath"
}

$scriptText = Get-Content -LiteralPath $ScriptPath -Raw -Encoding UTF8
$scriptB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($scriptText))

# Resolve the full path of System.Management.Automation.dll from the currently loaded assembly
$smaAssembly = [System.Management.Automation.PSObject].Assembly
$smaPath = $smaAssembly.Location
if (-not $smaPath -or -not (Test-Path -LiteralPath $smaPath)) {
  throw "System.Management.Automation.dll not found. Resolved path: '$smaPath'"
}

$csharp = @"
using System;
using System.IO;
using System.Text;
using System.Windows.Forms;
using System.Management.Automation;

namespace WorkPlannerHost
{
  static class Program
  {
    [STAThread]
    static void Main()
    {
      try
      {
        var exeDir = Path.GetDirectoryName(Application.ExecutablePath);
        if (!string.IsNullOrWhiteSpace(exeDir))
          Directory.SetCurrentDirectory(exeDir);

        var scriptB64 = "$scriptB64";
        var script = Encoding.UTF8.GetString(Convert.FromBase64String(scriptB64));

        using (var ps = PowerShell.Create())
        {
          ps.AddScript(script);
          ps.Invoke();
          if (ps.Streams.Error != null && ps.Streams.Error.Count > 0)
          {
            var sb = new StringBuilder();
            foreach (var e in ps.Streams.Error) sb.AppendLine(e.ToString());
            MessageBox.Show(sb.ToString(), "WorkPlanner - Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
          }
        }
      }
      catch (Exception ex)
      {
        MessageBox.Show(ex.ToString(), "WorkPlanner - Crash", MessageBoxButtons.OK, MessageBoxIcon.Error);
      }
    }
  }
}
"@

Add-Type -AssemblyName Microsoft.CSharp

$provider = New-Object Microsoft.CSharp.CSharpCodeProvider
$params = New-Object System.CodeDom.Compiler.CompilerParameters
$params.GenerateExecutable = $true
$params.GenerateInMemory = $false
$params.OutputAssembly = $OutExePath
$params.CompilerOptions = "/target:winexe /optimize+"
$params.ReferencedAssemblies.AddRange(@(
  "System.dll",
  "System.Core.dll",
  "System.Windows.Forms.dll",
  "System.Drawing.dll",
  $smaPath
))

$results = $provider.CompileAssemblyFromSource($params, $csharp)
if ($results.Errors.HasErrors) {
  $msg = ($results.Errors | ForEach-Object { $_.ToString() }) -join "`r`n"
  throw "Build failed:`r`n$msg"
}

"Built: $OutExePath"

