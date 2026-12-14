# Generate the Xcode project

Status: Accepted

## Context
Review project configuration as text.

## Decision
Use XcodeGen with `project.yml`; do not commit generated `.xcodeproj` files.

## Consequences
Generate project with XcodeGen before building locally or in CI.
CI installs the XcodeGen release pinned in [`scripts/install-xcodegen.sh`](../../scripts/install-xcodegen.sh) and verifies its SHA-256 checksum; change the pin there.
