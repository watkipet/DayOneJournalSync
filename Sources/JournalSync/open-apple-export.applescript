
tell application "System Events"
    if not UI elements enabled then error "Allow Accessibility access for the calling app, then retry."
    set journalProcess to missing value
    repeat 30 times
        set candidates to every application process whose bundle identifier is "com.apple.journal"
        if candidates is not {} then
            set journalProcess to item 1 of candidates
            if exists menu bar 1 of journalProcess then exit repeat
        end if
        delay 0.2
    end repeat
    if journalProcess is missing value then error "Journal did not open."
    tell journalProcess
        if not (exists menu bar item "File" of menu bar 1) then
            error "Journal's File menu was not found. Open File > Export in Journal."
        end if
        tell menu 1 of menu bar item "File" of menu bar 1
            repeat with itemName in {"Export…", "Export...", "Export", "Export Journal…", "Export Journal..."}
                if exists menu item (contents of itemName) then
                    if not enabled of menu item (contents of itemName) then
                        error "Journal's Export menu is disabled. Unlock Journal and select a journal."
                    end if
                    click menu item (contents of itemName)
                    return
                end if
            end repeat
        end tell
    end tell
    error "Journal's Export menu was not found. Open File > Export in Journal."
end tell
