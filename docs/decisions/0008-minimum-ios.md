# Minimum iOS version

Status: Accepted

## Context
Native client needs an initial deployment target.

## Decision
Owner decision 2026-12-17 (relayed by coordinator): iOS 27.0 minimum, built with the
iOS 27 SDK (Xcode 27.2). Every TestFlight upload on the 26.5 SDK got ITMS-90725.
Supersedes the iOS 26.0 default. Two-way door.

## Consequences
No support for older OS releases unless this decision changes.
App-running CI pins Xcode 27.2 on `xcode-27`. Swift CodeQL alone stays on Xcode 26.6
(no Swift 6.4 support): iOS 27-only APIs need `#if compiler(>=6.4)` until it does.
To change the iOS deployment target, edit `options.deploymentTarget.iOS` in `project.yml`.
