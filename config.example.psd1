@{
    Tracker = @{
        Enabled       = $true
        IntervalHours = 4
        AtLogon       = $true
        ShowToast     = $false
        # Paths relative to your home folder, absolute paths, or paths with %ENV_VAR%.
        TrackedFiles = @(
            '.gitconfig'
            '.gource-config'
            '.wslconfig'
            # '%APPDATA%\Code\User\settings.json'
        )
    }

    WinGet = @{
        UserEnabled    = $true
        StartTime      = '12:00'
        MachineEnabled = $true
        # Optional time for a standalone machine pass when UserEnabled is false.
        # MachineTime = '12:00'
    }
}
