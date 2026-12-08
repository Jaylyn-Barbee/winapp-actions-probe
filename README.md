# Windows runner probe

A manual GitHub Actions workflow that checks what GitHub-hosted Windows runners can do for a benchmark that has AI agents build and test Windows desktop apps. It uses no AI, no secrets and no tokens.

It runs on `windows-2022`, `windows-2025` and `windows-11-arm` (two copies each) and answers:

- Can the runner host a disposable VM: Windows Sandbox, a Hyper-V guest, or a Hyper-V isolated container?
- Is there an unlocked desktop where a window draws, takes the foreground and receives real keyboard input?
- Do the [winapp](https://github.com/microsoft/winappCli) `ui` commands work there?
- Does a signed MSIX install, appear in Start, open its file type, show a notification and register a startup task?
- Can a WinUI 3 app be created, launched and driven with `winapp new`, `winapp run` and `winapp ui`?
- Which image version did each job get, and did two jobs in one run get the same one?
- What happens to a job when Windows restarts in the middle of it?

Run it from the Actions tab (**Windows runner probe**, **Run workflow**). Each job writes a table to its summary and uploads its raw results.

`probe/OutcomeProbes.psm1` is copied unchanged from the winapp benchmark's apps harness (MIT license), so the notification, file-type and sign-in checks are the benchmark's own.

## Benchmark pilot

The `pilot` branch holds the winapp benchmark harness (from microsoft/winappCli) and `.github/workflows/benchmark-pilot.yml`, which runs one benchmark trial per job on `windows-2025`. The copy of that workflow on `main` only lets it be started; start it with `gh workflow run benchmark-pilot.yml --ref pilot`. Real runs use AI credits and wait for approval in the `benchmark` environment.
