@{
    Tracker = @{
        Enabled       = $true
        IntervalHours = 4
        AtLogon       = $true
        ShowToast     = $false
    }

    WinGet = @{
        UserEnabled    = $true
        UserTime       = '12:00'
        MachineEnabled = $true
        # Optional time for a standalone machine pass when UserEnabled is false.
        # MachineTime = '12:00'
    }
}
