# Minimum iOS version

Status: Accepted

## Context
Native client needs an initial deployment target.

## Decision
Default to iOS 26.0. Two-way door.

## Consequences
No support for older OS releases unless this decision changes.
To change the iOS deployment target, edit `options.deploymentTarget.iOS` in `project.yml`.
