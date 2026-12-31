@AGENTS.md

## Builds and checks run on GitHub Actions

The owner's computer is weak: only write code on it. Unless the owner asks, do not install or run there the JDK, Android SDK, Gradle, an emulator or any `flutter` build, run, analyze or test command. Push the branch and read the result of the `Android` workflow. Details: `AGENTS.md`, "Setup and commands".

## Keep checks fast, with the same coverage

Every test and CI step, new or changed, takes as little time as possible without dropping any check. Rules: `AGENTS.md`, "Keep checks fast, with the same coverage".
