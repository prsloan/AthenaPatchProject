// AthenaPatchClient -- Keeps blocking library calls (file hashing, pgrep, Steam config parsing) off the main thread.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Runs synchronous, blocking work away from the main actor and returns its result.
///
/// `AthenaPatchInterface` is deliberately synchronous where it only touches the disk, so it can be
/// used from scripts and tests without ceremony. A GUI must not make those calls on the main
/// thread: a slow disk or a large payload would freeze the window. View models route them through here.
func runOffMain<T: Sendable>(
    priority: TaskPriority = .userInitiated,
    _ work: @escaping @Sendable () throws -> T
) async throws -> T {
    try await Task.detached(priority: priority) { try work() }.value
}

/// Non-throwing variant of `runOffMain`.
func runOffMain<T: Sendable>(
    priority: TaskPriority = .userInitiated,
    _ work: @escaping @Sendable () -> T
) async -> T {
    await Task.detached(priority: priority) { work() }.value
}
