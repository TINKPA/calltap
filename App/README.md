# App (Phase 2)

The SwiftUI menu bar app: prompt panel, Library window, Settings,
Onboarding (with the system-audio self-test) and Sparkle. It is a thin
layer over the `Recording` product of the root `Package.swift`; all logic
stays in the package so `swift test` covers it. See docs/ARCHITECTURE.md §8–§9.
