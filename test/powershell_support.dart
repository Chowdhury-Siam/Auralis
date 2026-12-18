import 'dart:io';

/// These fixtures need the PowerShell CLI, but never run Windows binaries.
Object powerShellSkip() {
  // The Windows release job requires PowerShell and should fail if it is absent.
  if (Platform.isWindows) return false;
  try {
    final result = Process.runSync('pwsh', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r'if ($PSVersionTable.PSVersion -lt [version]"7.4") { exit 1 }',
    ]);
    if (result.exitCode == 0) return false;
  } on ProcessException {
    // PowerShell is optional for local Flutter runs.
  }
  return 'Requires PowerShell 7.4 or newer.';
}
