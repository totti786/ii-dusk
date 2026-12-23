# ii Programs

The programs the user installed, where each one lives, how it was installed, and a clean uninstall.

```
qs -p apps/programs.qml                                   # open
qs -p apps/programs.qml ipc call programs uninstall ID    # open on a program's uninstall sheet
```

- `ProgramsAppContent.qml`: frame, filters, search, sorting, the side sheet and the result messages.
- `components/ProgramSheet.qml`: the plan of one removal. The only place that starts one.
- `components/ProgramsStyle.qml`: measures and the install types (add a new type here and in the script).
- `../services/ProgramsService.qml`: runs `scripts/programs/programs.py` and holds its answers.

The script decides what is a program, what may be removed and how. Its `list` and `plan` commands only read;
`uninstall` needs the token of the plan the user saw, so nothing else can be removed than what was shown.

On a pacman system the window also carries the Packages pages (all packages, search and install, updates, cache
and unused dependencies). They are `modules/ii/packages` and `services/PackagesService.qml`, linked in under
`apps/`; `programs.py preview` answers what a removal there would take. This replaced the separate Packages
window: the shell's `packages` IPC target and `packagesToggle` shortcut open this app on its updates.

Tests: `python3 scripts/tests/test_programs.py`.
