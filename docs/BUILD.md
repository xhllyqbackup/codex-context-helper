# Build and test / 构建与测试

## Windows (x64)
Developer dependencies: Windows, .NET Framework 4.x compiler, Visual Studio Build Tools with Desktop development with C++, Windows SDK. PowerShell from the repository root:

    cd windows
    .\build.ps1
    .\build-native.ps1
    .\test.ps1

Output: windows/build/Codex上下文调整助手便携版.exe. Both build scripts accept -OutputDirectory; native script also accepts -ManagedExePath and -WindowsSdkDirectory. Test data is synthetic; never use your actual Codex config or cache.

## macOS (Apple Silicon)
Install current Apple Command Line Tools, then:

    cd macos
    zsh tools/build-macos.sh --test
    zsh tools/package-macos.sh

Default output macos/build and macos/distribution. Override CONTEXT_HELPER_BUILD_ROOT if needed. Tests use an isolated test root. The application is ad-hoc signed, not notarized.

## Release scope
Published binaries are the previously locally validated builds. Public export removes internal records, uses portable build/test paths and synthetic fixtures; binary reproducibility is not claimed. Native platform testing does not prove live Codex inference/compaction. See CHANGELOG.md.
